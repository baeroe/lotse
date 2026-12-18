import Foundation

/// Eine Zeile im Reiter „Protokoll“: Zeit, Art, Haupttext und eine kleine Zeile darunter.
public struct TraceLine: Equatable, Sendable, Identifiable {
    public enum Style: Equatable, Sendable { case turnStart, turnEnd, user, assistant, tool, toolFailed, asked, announced, receipt }

    public var id: Int
    public var time: String
    public var style: Style
    public var text: String
    public var detail: String?

    public init(id: Int, time: String, style: Style, text: String, detail: String?) {
        self.id = id; self.time = time; self.style = style; self.text = text; self.detail = detail
    }
}

/// Trace als lesbares Gespräch (wie `scripts/trace.jq`): Nutzer, Lotse, Werkzeuge mit kurzen Argumenten und Ergebnis,
/// Rückfragen und Ankündigungen mit Entscheidung, Zugende mit Grund. Maskiertes („***“) bleibt, wie es im Trace steht.
/// Jeder Text ist fremd (Bildschirm, Modell, MCP): einzeilig („⏎ “ statt Umbruch, sonst könnte er eine eigene Zeile
/// „Lotse …“ vortäuschen), Unsichtbares als ⍰ (`ChangeText.kind`, wie in den Bestätigungsfenstern), gekürzt.
public enum TraceFormat {
    /// Höchstlänge eines Argumentwerts bzw. der Ergebniszeile.
    static let valueLimit = 60
    static let resultLimit = 120
    /// Höchstlänge von Fließtext (Nutzer, Lotse, Rückfrage).
    static let textLimit = 2000

    public static func lines(_ entries: [TraceEntry], timeZone: TimeZone = .current) -> [TraceLine] {
        var clock = Date.FormatStyle(date: .omitted, time: .standard, locale: Locale(identifier: L10n.language.rawValue))
        clock.timeZone = timeZone
        var used = Set<Int>()
        return entries.enumerated().compactMap { index, entry in
            guard let (style, text, detail) = describe(entry.event) else { return nil }
            // seq als Identität (stabil beim Nachlaufen); fehlt sie oder ist doppelt, die Stelle (negativ, kollidiert nie mit seq).
            let id = entry.seq > 0 && used.insert(entry.seq).inserted ? entry.seq : -(index + 1)
            return TraceLine(id: id, time: entry.time.map { $0.formatted(clock) } ?? "", style: style, text: text, detail: detail)
        }
    }

    private static func describe(_ event: TraceEntry.Event) -> (TraceLine.Style, String, String?)? {
        switch event {
        case .turnStart:
            return (.turnStart, L("Neuer Zug"), nil)
        case .turnEnd(let reason, let steps):
            return (.turnEnd, (steps == 1 ? L("Zugende: %@, 1 Schritt", endReason(reason)) : L("Zugende: %@, %lld Schritte", endReason(reason), steps)), nil)
        case .user(let text, let context, let via):
            let detail = via.map { L("Antwort per %@", $0 == "voice" ? L("Sprache") : clean($0, textLimit)) } ?? context.map { clean($0, textLimit) }
            return (.user, clean(text, textLimit), detail)
        case .assistant(let text):
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return (.assistant, clean(text, textLimit), nil)
        case .tool(let tool):
            let args = arguments(tool.arguments)
            var detail = "\(tool.ms) ms"
            let result = clean(firstLine(tool.result), resultLimit)
            if !result.isEmpty { detail += " → " + result }
            if tool.images > 0 { detail += " · " + (tool.images == 1 ? L("1 Bild") : L("%lld Bilder", tool.images)) }
            let name = clean(tool.name, valueLimit)
            return (tool.ok ? .tool : .toolFailed, args.isEmpty ? name : "\(name) \(args)", detail)
        case .approval(let a):
            var detail = a.asked
                ? "\(clean(a.reason ?? "", textLimit)) → \(answer(a))"
                : (a.answer == "ok" ? L("ausgeführt") : a.answer == "cancelled" ? L("abgebrochen") : clean(a.answer, valueLimit))
            // Nur Abweichungen vom Standard nennen; ältere Zeilen mit „normal“/„noQuestions“ wie Auto bzw. Bypass.
            if let level = ApprovalLevel.parse(a.level), level != .auto { detail += " · " + L("Modus „%@“", level.title) }
            return (a.asked ? .asked : .announced, (a.asked ? L("Rückfrage: %@", clean(a.summary, textLimit)) : L("Angekündigt: %@", clean(a.summary, textLimit))), detail)
        case .receipt(let r):
            return (.receipt, receipt(r), nil)
        case .judge(let j):
            let allowed = j.decision == "allow"
            var detail = "\(clean(j.tool, valueLimit)) · \(j.ms) ms"
            if !j.reason.isEmpty { detail += " · " + clean(j.reason, valueLimit) }
            if let f = j.failure { detail += " · " + L("ohne Urteil (%@)", clean(f, valueLimit)) }
            return (allowed ? .announced : .asked, allowed ? L("Prüfer: erlaubt") : L("Prüfer: nachfragen"), detail)
        }
    }

    /// Eine Zeile: Auslöser · Modell und Nachdenken · Stufe · schreibende Aufrufe (Freigabe, ✓/✗, Beleg) · Ende.
    static func receipt(_ r: TraceReceipt) -> String {
        let trigger = switch r.trigger {
        case "talk": L("Sprechtaste %@", clean(r.key ?? "?", valueLimit))
        case "watch": L("Wache „%@“ (%@)", clean(r.title ?? "", valueLimit), clean(r.watchID ?? "", valueLimit))
        default: clean(r.trigger, valueLimit)
        }
        let provider = ModelProvider(rawValue: r.provider)?.displayName ?? clean(r.provider, valueLimit)
        let think = switch r.think {
        case "false": L("Aus")
        case "low": L("Niedrig")
        case "high": L("Hoch")
        default: clean(r.think, valueLimit)
        }
        let level = L("Modus „%@“", ApprovalLevel.parse(r.level)?.title ?? clean(r.level, valueLimit))
        let writes = r.writes.isEmpty ? L("keine Schreibzugriffe") : r.writes.prefix(10).map { w in
            // „Prüfer erlaubt“ steht schon als Freigabe da; sonst nennt die Zeile, dass der Prüfer gefragt wurde.
            let judge = w.judge.map { w.auth == RunReceipt.Authorization.judged.rawValue ? ""
                : ", " + ($0 == "allow" ? L("Prüfer: erlaubt") : L("Prüfer: nachfragen")) } ?? ""
            var s = "\(clean(w.tool, valueLimit)) (\(authorization(w.auth))\(judge)) \(w.ok ? "✓" : "✗")"
            if let e = w.evidence, !e.isEmpty { s += " " + clean(e, valueLimit) }
            return s
        }.joined(separator: ", ") + (r.writes.count > 10 ? ", …" : "")
        let end = switch r.end {
        case "found": L("Treffer")
        case "notFound": L("nichts gefunden")
        case "failed": L("Fehler")
        default: endReason(r.end)
        }
        let parts = [trigger, "\(provider) \(clean(r.model, valueLimit)), " + L("Nachdenken %@", think), level, writes, L("Ende: %@", end)]
        return L("Beleg: %@", parts.joined(separator: " · "))
    }

    private static func authorization(_ raw: String) -> String {
        switch RunReceipt.Authorization(rawValue: raw) {
        case .yes: L("Ja")
        case .yesAlways: L("Ja, immer")
        case .bypass: L("Modus „%@“", ApprovalLevel.bypass.title)
        case .judged: L("Prüfer erlaubt")
        case .blocked: L("gesperrter Ort")
        case .autoApproved: L("früheres „Ja, immer“")
        case .announced: L("angekündigt")
        case .free: L("ohne Freigabe")
        case .declined: L("abgelehnt")
        case .expired: L("keine Antwort")
        case .cancelled: L("abgebrochen")
        case .refused: L("im Hintergrund nicht erlaubt")
        case .invalid: L("ungültig")
        case nil: raw == "noQuestions" ? L("Modus „%@“", ApprovalLevel.bypass.title) : clean(raw, valueLimit)  // ältere Protokolle
        }
    }

    private static func endReason(_ reason: String) -> String {
        ["done": L("fertig"), "cancelled": L("abgebrochen"), "error": L("Fehler"), "maxSteps": L("Schritte aufgebraucht")][reason] ?? clean(reason, valueLimit)
    }

    private static func answer(_ a: TraceApproval) -> String {
        switch a.answer {
        case "yes": L("Ja")
        case "yesAlways": L("Ja, immer")
        case "no": L("Nein")
        case "expired": L("keine Antwort")
        case "other": L("Anders: „%@“", clean(a.said ?? "", textLimit))
        default: clean(a.answer, valueLimit)
        }
    }

    /// `key: value, …` nach Schlüssel sortiert; Texte in Anführungszeichen, einzeilig und gekürzt.
    private static func arguments(_ value: JSONValue) -> String {
        guard case .object(let fields) = value else { return short(value) }
        return fields.keys.sorted().map { "\(clean($0, valueLimit)): \(short(fields[$0]!))" }.joined(separator: ", ")
    }

    private static func short(_ value: JSONValue) -> String {
        switch value {
        case .string(let s): "\"" + clean(s, valueLimit, lineBreak: "⏎") + "\""
        case .number(let n): n.rounded() == n && abs(n) < 1e15 ? String(Int(n)) : String(n)
        case .bool(let b): b ? "true" : "false"
        case .null: "null"
        case .array, .object: clean((try? value.encoded()).flatMap { String(data: $0, encoding: .utf8) } ?? "", valueLimit, lineBreak: "⏎")
        }
    }

    /// Einzeilig und sichtbar: Zeilenumbrüche (\r\n, \r, NEL, U+2028/2029) werden `lineBreak` („⏎ “ im Fließtext, „⏎“ in
    /// Argumenten, damit ein Umbruch im Wert auffällt), Tab ein Leerzeichen, Unsichtbares ⍰, exotische Leerzeichen ein
    /// normales; höchstens `limit` Zeichen, dann „…“. Gearbeitet wird nur auf dem Anfang, auch bei 100 KB.
    static func clean(_ s: String, _ limit: Int, lineBreak: String = "⏎ ") -> String {
        var out = String.UnicodeScalarView()
        var lastCR = false
        // Jedes Zeichen hat mindestens einen Skalar; mehr als limit+1 Zeichen braucht es nie.
        let window = 4 * (limit + 1)
        let longer = s.unicodeScalars.count > window
        for u in s.unicodeScalars.prefix(window) {
            if u == "\n", lastCR { lastCR = false; continue }
            lastCR = u == "\r"
            switch u {
            case "\n", "\r", "\u{85}", "\u{2028}", "\u{2029}": out.append(contentsOf: lineBreak.unicodeScalars)
            case "\t": out.append(" ")
            default:
                switch ChangeText.kind(u) {
                case .plain: out.append(u)
                case .invisible: out.append("⍰")
                case .space: out.append(" ")
                }
            }
        }
        let text = String(out)
        return text.count > limit || longer ? String(text.prefix(limit)) + "…" : text
    }

    /// Erste nicht leere Zeile (jede Art von Zeilenumbruch), ohne Rand.
    private static func firstLine(_ s: String) -> String {
        let head = String(s.unicodeScalars.prefix(4 * (resultLimit + 1)))
        return head.split(whereSeparator: { $0.isNewline }).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    }

    /// „Heute“, „Gestern“, sonst Wochentag und Datum; `day` und `today` als „yyyy-MM-dd“ (Ortszeit, wie die Dateinamen).
    public static func dayLabel(_ day: String, today: String) -> String {
        let parse = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day().dateSeparator(.dash)
        guard let date = try? parse.parse(day), let now = try? parse.parse(today) else { return day }
        let days = Int((now.timeIntervalSince(date) / 86_400).rounded())
        if days == 0 { return L("Heute") }
        if days == 1 { return L("Gestern") }
        var style = Date.FormatStyle(locale: Locale(identifier: L10n.language.rawValue)).weekday(.wide).day(.defaultDigits).month(.defaultDigits)
        style.timeZone = .gmt
        return date.formatted(style)
    }
}
