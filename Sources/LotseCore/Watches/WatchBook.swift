import Foundation

/// Die aktiven Wachen als reiner Zustand (ohne Uhr und Tasks; `WatchScheduler` treibt ihn). Grenzen: höchstens
/// `maxActive` gleichzeitig, jede lebt höchstens `maxLifetime`.
public struct WatchBook: Sendable {
    public static let maxActive = 10
    public static let maxLifetime: TimeInterval = 24 * 3600
    /// Ohne Ende: `until` zwei Stunden, sonst heute 23:00 (bzw. morgen, wenn das keine zwei Läufe mehr sind).
    public static let defaultUntil: TimeInterval = 2 * 3600
    public static let defaultEndHour = 23
    public static let maxFailures = 3
    static let reportedLimit = 10

    public private(set) var watches: [Watch] = []
    public let calendar: Calendar
    private var counter = 0

    public init(timeZone: TimeZone) {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        calendar = c
    }

    public func watch(_ id: String) -> Watch? { watches.first { $0.id == id } }

    /// Ende aus Angabe oder Standard, gegen die Grenzen geprüft.
    func resolveEnd(_ r: WatchRequest, now: Date) -> Result<Date, WatchRefusal> {
        let first = now.addingTimeInterval(Double(r.interval) * 60)
        let latest = now.addingTimeInterval(Self.maxLifetime)
        switch r.endsAt {
        case .clock(let h, let m):
            guard var end = calendar.date(bySettingHour: h, minute: m, second: 0, of: now) else { return .failure(WatchRefusal("ends_at is invalid.")) }
            if end <= now { end = calendar.date(byAdding: .day, value: 1, to: end) ?? end }
            return end < first ? .failure(WatchRefusal("ends_at \(WatchTime.model(end, now: now, calendar: calendar)) is before the first run at \(WatchTime.model(first, now: now, calendar: calendar)). Use a shorter interval or a later ends_at, or leave ends_at out.")) : .success(end)
        case .date(let end):
            if end <= now { return .failure(WatchRefusal("ends_at is in the past. Use a later time or leave ends_at out.")) }
            if end > latest { return .failure(WatchRefusal("ends_at is more than 24 hours away; a watch lives at most 24 hours. Use an earlier end or tell the user.")) }
            return end < first ? .failure(WatchRefusal("ends_at \(WatchTime.model(end, now: now, calendar: calendar)) is before the first run at \(WatchTime.model(first, now: now, calendar: calendar)). Use a shorter interval or a later ends_at, or leave ends_at out.")) : .success(end)
        case nil:
            var end: Date
            if r.kind == .until {
                end = now.addingTimeInterval(Self.defaultUntil)
            } else {
                end = calendar.date(bySettingHour: Self.defaultEndHour, minute: 0, second: 0, of: now) ?? latest
                if end.timeIntervalSince(now) < 2 * Double(r.interval) * 60 { end = calendar.date(byAdding: .day, value: 1, to: end) ?? latest }
            }
            end = max(end, first)  // mindestens ein Lauf
            return .success(min(end, latest))
        }
    }

    /// Legt eine Wache an (Grenzen, Ende, eindeutiger Titel).
    public mutating func start(_ r: WatchRequest, now: Date, foreign: Bool) -> Result<Watch, WatchRefusal> {
        if let same = watches.first(where: { $0.title.lowercased() == r.title.lowercased() }) {
            return .failure(WatchRefusal("A watch named '\(same.title)' is already active (id \(same.id)). Stop it first or choose another title."))
        }
        guard watches.count < Self.maxActive else {
            return .failure(WatchRefusal("At most \(Self.maxActive) watches can be active. Stop one first (watch_list, watch_stop)."))
        }
        let end: Date
        switch resolveEnd(r, now: now) {
        case .failure(let f): return .failure(f)
        case .success(let e): end = e
        }
        counter += 1
        let w = Watch(id: "w\(counter)", kind: r.kind, title: r.title, check: r.check, message: r.message, interval: r.interval,
                      start: now, end: end, maxCount: r.maxCount, foreign: foreign)
        watches.append(w)
        return .success(w)
    }

    public mutating func remove(_ id: String) -> Watch? {
        guard let i = watches.firstIndex(where: { $0.id == id }) else { return nil }
        return watches.remove(at: i)
    }

    /// Wachen zu einem Titel: gleich (ohne Groß/klein), sonst eindeutig enthalten (in beide Richtungen, „Wasser“ ↔ „Wassertrinken“).
    public func matching(title: String) -> [Watch] {
        let t = title.trimmingCharacters(in: .whitespaces).lowercased()
        guard !t.isEmpty else { return [] }
        let exact = watches.filter { $0.title.lowercased() == t }
        if !exact.isEmpty { return exact }
        return watches.filter { $0.title.lowercased().contains(t) || t.contains($0.title.lowercased()) }
    }

    /// Fällige Läufe: Erinnerungen kommen als Liste zurück (gezählt), Prüfungen werden als wartend markiert (höchstens eine
    /// je Wache; `running` hat gerade eine laufende und bekommt keine weitere). Verpasste Termine fallen weg.
    mutating func markDue(now: Date, running: String?) -> [Watch] {
        var fired: [Watch] = []
        for i in watches.indices where watches[i].nextRun <= now {
            let slot = watches[i].nextRun
            watches[i].nextRun = watches[i].slot(after: now)
            guard slot <= watches[i].end else { continue }
            switch watches[i].kind {
            case .reminder:
                watches[i].count += 1
                fired.append(watches[i])
            case .until, .every:
                if watches[i].id != running, !watches[i].pending {
                    watches[i].pending = true
                    watches[i].pendingSince = slot
                }
            }
        }
        return fired
    }

    /// Nächste wartende Prüfung (die am längsten wartet) und als laufend vom Warten genommen.
    mutating func takePending() -> Watch? {
        guard let i = watches.indices.filter({ watches[$0].pending }).min(by: {
            (watches[$0].pendingSince ?? .distantPast) < (watches[$1].pendingSince ?? .distantPast)
        }) else { return nil }
        watches[i].pending = false
        watches[i].pendingSince = nil
        return watches[i]
    }

    /// Eine abgebrochene Prüfung (Nutzer-Zug) wartet wieder.
    mutating func requeue(_ id: String, since: Date) {
        guard let i = watches.firstIndex(where: { $0.id == id }) else { return }
        watches[i].pending = true
        watches[i].pendingSince = watches[i].pendingSince ?? since
    }

    /// Fertig nach Endzeit oder Anzahl: kein Lauf mehr bis `end`, keiner wartet oder läuft.
    mutating func expired(running: String?) -> [(Watch, WatchEndReason)] {
        var out: [(Watch, WatchEndReason)] = []
        watches.removeAll { w in
            guard w.id != running, !w.pending else { return false }
            if let max = w.maxCount, w.count >= max { out.append((w, .count)); return true }
            if w.nextRun > w.end { out.append((w, .endTime)); return true }
            return false
        }
        return out
    }

    /// Ergebnis einer Prüfung eintragen. Liefert die Meldung (nil: kein neuer Treffer) und ggf. das Ende.
    mutating func record(_ id: String, outcome: WatchCheckResult.Outcome) -> (watch: Watch, hit: String?, end: WatchEndReason?)? {
        guard let i = watches.firstIndex(where: { $0.id == id }) else { return nil }
        switch outcome {
        case .found(let message):
            watches[i].failures = 0
            if watches[i].kind == .every, watches[i].reported.contains(where: { Self.same($0, message) }) {
                return (watches[i], nil, nil)
            }
            watches[i].count += 1
            watches[i].reported = Array((watches[i].reported + [message]).suffix(Self.reportedLimit))
            let w = watches[i]
            if w.kind == .until { watches.remove(at: i); return (w, message, .found) }
            if let max = w.maxCount, w.count >= max { watches.remove(at: i); return (w, message, .count) }
            return (w, message, nil)
        case .notFound:
            watches[i].failures = 0
            return (watches[i], nil, nil)
        case .failed:
            watches[i].failures += 1
            let w = watches[i]
            if w.failures >= Self.maxFailures { watches.remove(at: i); return (w, nil, .failures) }
            return (w, nil, nil)
        case .cancelled:
            return (watches[i], nil, nil)
        }
    }

    /// Gleiche Meldung: ohne Groß/klein und Leerraum-Unterschiede.
    static func same(_ a: String, _ b: String) -> Bool {
        func norm(_ s: String) -> String { s.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        return norm(a) == norm(b)
    }

    /// Frühester künftiger Termin (für den Wecker).
    var nextWake: Date? { watches.map(\.nextRun).min() }
}
