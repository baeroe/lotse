import Foundation

/// Art einer Wache (Toolkit-Design, Nachtrag 2026-12-17 „Wachen“): `until` prüft bis zum ersten Treffer und endet dann,
/// `every` meldet jeden neuen Treffer, `reminder` prüft nichts und sagt nur den Text an.
public enum WatchKind: String, Sendable, CaseIterable {
    case until, every, reminder

    /// Für Werkzeugergebnisse (englisch).
    var modelText: String {
        switch self {
        case .until: "checks until the first hit"
        case .every: "reports every new hit"
        case .reminder: "reminder"
        }
    }

    /// Für Menüleiste (lokalisiert).
    public var title: String {
        switch self {
        case .until: L("bis zum Treffer")
        case .every: L("jeder Treffer")
        case .reminder: L("Erinnerung")
        }
    }
}

/// Ein Einwand gegen einen Aufruf, englisch fürs Modell.
public struct WatchRefusal: Error, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
}

/// Geprüfte Argumente von `watch_start`; Ende und Grenzen löst `WatchBook.start` gegen die Uhr auf.
public struct WatchRequest: Equatable, Sendable {
    public enum EndsAt: Equatable, Sendable {
        /// „HH:MM“: heute, oder morgen, wenn die Uhrzeit schon vorbei ist.
        case clock(hour: Int, minute: Int)
        case date(Date)
    }

    public static let maxInterval = 1440
    public static let maxCountLimit = 1000
    public static let titleLimit = 60
    public static let textLimit = 500

    public var kind: WatchKind
    public var title: String
    public var check: String?
    public var message: String?
    /// Minuten, 1…1440.
    public var interval: Int
    public var endsAt: EndsAt?
    /// Ansagen bzw. Treffer, danach endet die Wache; bei `until` ohne Bedeutung (nil).
    public var maxCount: Int?

    public init(kind: WatchKind, title: String, check: String? = nil, message: String? = nil, interval: Int,
                endsAt: EndsAt? = nil, maxCount: Int? = nil) {
        self.kind = kind; self.title = title; self.check = check; self.message = message; self.interval = interval
        self.endsAt = endsAt; self.maxCount = kind == .until ? nil : maxCount
    }

    /// Prüft die Argumente; ISO-Zeiten ohne Zone gelten in `timeZone`.
    public static func parse(_ args: JSONValue, timeZone: TimeZone) -> Result<WatchRequest, WatchRefusal> {
        func refuse(_ p: ToolError.Problem) -> Result<WatchRequest, WatchRefusal> {
            .failure(WatchRefusal(ToolError.invalidArguments(WatchTools.start, [p])))
        }
        func given(_ key: String) -> JSONValue? { args[key].flatMap { $0 == .null ? nil : $0 } }
        guard args.objectValue != nil || args == .null else { return .failure(WatchRefusal(ToolError.notAnObject(WatchTools.start, got: args))) }
        let kinds = WatchKind.allCases.map(\.rawValue)
        guard let rawKind = given("kind") else { return refuse(.missing("kind", kinds.joined(separator: ", "))) }
        guard let kind = rawKind.stringValue.flatMap({ WatchKind(rawValue: $0.trimmingCharacters(in: .whitespaces).lowercased()) }) else {
            return refuse(.notAllowed("kind", kinds, got: rawKind))
        }
        guard let title = args["title"]?.stringValue.map({ clean($0, limit: titleLimit) }), !title.isEmpty else {
            return refuse(.missing("title", "a short name the user can refer to"))
        }
        let check = args["check"]?.stringValue.map { clean($0, limit: textLimit) }.flatMap { $0.isEmpty ? nil : $0 }
        let message = args["message"]?.stringValue.map { clean($0, limit: textLimit) }.flatMap { $0.isEmpty ? nil : $0 }
        if kind != .reminder, check == nil { return refuse(.missing("check", "for kind \(kind.rawValue), what to check, naming the tool to use")) }
        if kind == .reminder, message == nil { return refuse(.missing("message", "for kind reminder, what to tell the user")) }
        guard let rawInterval = given("interval_minutes") else {
            return refuse(.missing("interval_minutes", "minutes between runs, 1 to \(maxInterval); ask the user if they did not say how often"))
        }
        guard case .success(let interval?) = integer(rawInterval, in: 1...maxInterval) else {
            return refuse(.range("interval_minutes", "an integer from 1 to \(maxInterval)", got: rawInterval))
        }
        guard case .success(let maxCount) = integer(args["max_count"], in: 1...maxCountLimit) else {
            return refuse(.range("max_count", "an integer from 1 to \(maxCountLimit)", got: args["max_count"]))
        }
        var endsAt: EndsAt?
        if let raw = given("ends_at") {
            let endForm = "a local time HH:MM or an ISO 8601 date-time"
            guard let text = raw.stringValue?.trimmingCharacters(in: .whitespaces) else { return refuse(.type("ends_at", endForm, got: raw)) }
            if !text.isEmpty {
                guard let parsed = parseEnd(text, timeZone: timeZone) else { return refuse(.type("ends_at", endForm, got: raw)) }
                endsAt = parsed
            }
        }
        return .success(WatchRequest(kind: kind, title: title, check: kind == .reminder ? nil : check, message: message,
                                     interval: interval, endsAt: endsAt, maxCount: maxCount))
    }

    /// „18:30“, „8:05“ oder ISO 8601 („2026-12-17T18:30“, mit Sekunden, Zone oder Leerzeichen statt T).
    static func parseEnd(_ text: String, timeZone: TimeZone) -> EndsAt? {
        if let m = text.wholeMatch(of: /(\d{1,2})[:.](\d{2})/), let h = Int(m.1), let min = Int(m.2), (0...23).contains(h), (0...59).contains(min) {
            return .clock(hour: h, minute: min)
        }
        let iso = text.replacingOccurrences(of: " ", with: "T")
        let zoned = ISO8601DateFormatter()
        zoned.formatOptions = [.withInternetDateTime]
        if let d = zoned.date(from: iso) { return .date(d) }
        zoned.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = zoned.date(from: iso) { return .date(d) }
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.timeZone = timeZone
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm"] {
            local.dateFormat = format
            if let d = local.date(from: iso) { return .date(d) }
        }
        return nil
    }

    /// nil = nicht angegeben; Zahlen auch als Text („5“), wie manche Modelle sie schicken.
    static func integer(_ raw: JSONValue?, in range: ClosedRange<Int>) -> Result<Int?, WatchRefusal> {
        guard let raw, raw != .null else { return .success(nil) }
        let d = raw.doubleValue ?? raw.stringValue.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard let d, let i = Int(exactly: d), range.contains(i) else { return .failure(WatchRefusal("out of range")) }
        return .success(i)
    }

    /// Einzeilig, ohne Steuerzeichen, gekürzt.
    static func clean(_ s: String, limit: Int) -> String {
        let flat = String(s.map { c in c.unicodeScalars.contains { $0.properties.generalCategory == .control || $0.value == 0x2028 || $0.value == 0x2029 } ? " " : c })
        let trimmed = flat.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return trimmed.count > limit ? String(trimmed.prefix(limit)) + "…" : trimmed
    }
}

/// Eine aktive Wache. Läufe zu `start + interval·n` (n ≥ 1), solange `nextRun ≤ end`.
public struct Watch: Equatable, Sendable, Identifiable {
    public let id: String
    public let kind: WatchKind
    public let title: String
    public let check: String?
    public let message: String?
    /// Minuten.
    public let interval: Int
    public let start: Date
    public let end: Date
    public let maxCount: Int?
    /// Der Zug, der sie angelegt hat, hatte Fremdinhalt gelesen: Prüfungen und Meldungen gelten als markiert.
    public let foreign: Bool
    public internal(set) var nextRun: Date
    /// Ein Lauf ist fällig, wartet aber (Nutzer-Zug, andere Prüfung); nie mehr als einer.
    public internal(set) var pending = false
    public internal(set) var pendingSince: Date?
    /// Ansagen (`reminder`) bzw. gemeldete Treffer.
    public internal(set) var count = 0
    /// Schon gemeldete Treffer (`every`), die letzten `WatchBook.reportedLimit`.
    public internal(set) var reported: [String] = []
    /// Gescheiterte Prüfungen in Folge.
    public internal(set) var failures = 0

    public init(id: String, kind: WatchKind, title: String, check: String?, message: String?, interval: Int, start: Date,
                end: Date, maxCount: Int?, foreign: Bool) {
        self.id = id; self.kind = kind; self.title = title; self.check = check; self.message = message
        self.interval = interval; self.start = start; self.end = end; self.maxCount = maxCount; self.foreign = foreign
        nextRun = start.addingTimeInterval(Double(interval) * 60)
    }

    /// Erster Termin nach `date` (verpasste werden übersprungen).
    func slot(after date: Date) -> Date {
        let step = Double(interval) * 60
        let n = max(1, Int((date.timeIntervalSince(start) / step).rounded(.down)) + 1)
        var next = start.addingTimeInterval(Double(n) * step)
        if next <= date { next = next.addingTimeInterval(step) }  // Rundung
        return next
    }
}

/// Warum eine Wache endet.
public enum WatchEndReason: String, Sendable {
    /// `until`: Treffer gemeldet.
    case found
    /// Endzeit erreicht.
    case endTime
    /// `max_count` erreicht.
    case count
    /// Drei Prüfungen in Folge gescheitert.
    case failures
    /// Gestoppt (Werkzeug, Menü, Insel).
    case stopped

    /// Kurzer Hinweis in der Insel, wenn eine Wache von selbst endet: nur `until` ohne Treffer und nach drei Fehlschlägen.
    public func note(for watch: Watch) -> String? {
        switch self {
        case .failures: L("Wache „%@“ beendet: Die Prüfung ist dreimal hintereinander gescheitert.", watch.title)
        case .endTime, .count: watch.kind == .until ? L("Wache „%@“ beendet, nichts gefunden.", watch.title) : nil
        case .found, .stopped: nil
        }
    }
}

/// Zeitangaben für Werkzeugergebnisse (englisch, 24 h) und die Menüleiste.
enum WatchTime {
    static func clock(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    /// „23:00“ heute, sonst „tomorrow 23:00“ (eine Wache lebt höchstens 24 Stunden).
    static func model(_ date: Date, now: Date, calendar: Calendar) -> String {
        calendar.isDate(date, inSameDayAs: now) ? clock(date, calendar: calendar) : "tomorrow \(clock(date, calendar: calendar))"
    }

    static func local(_ date: Date, now: Date, calendar: Calendar) -> String {
        calendar.isDate(date, inSameDayAs: now) ? clock(date, calendar: calendar) : L("morgen %@", clock(date, calendar: calendar))
    }

    static func interval(_ minutes: Int) -> String {
        minutes % 60 == 0 ? "every \(minutes / 60) h" : "every \(minutes) min"
    }
}
