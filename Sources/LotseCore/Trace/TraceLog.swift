import Foundation
import os

/// Messprotokoll: eine JSON-Zeile je Zug-Anfang/-Ende, Nutzertext, LLM-Aufruf, Modellantwort, Freigabe und Tool-Lauf,
/// eine Datei je Tag. Bilder nie, eingesetzte MCP-Geheimnisse geschwärzt, Query-Strings von Adressen maskiert.
public actor TraceLog {
    private let directory: URL
    private var enabled: Bool
    private let now: @Sendable () -> Date
    private let logger = Logger(subsystem: "dev.hauss.lotse", category: "trace")
    private var redactions: [String] = []

    public init(directory: URL, enabled: Bool, now: @escaping @Sendable () -> Date = Date.init) {
        self.directory = directory
        self.enabled = enabled
        self.now = now
    }

    public func setEnabled(_ enabled: Bool) { self.enabled = enabled }

    /// `model` wie in `ChatRequest.model` (Cloud mit Anbieter-Präfix); die Zeile nennt Anbieter und Modell getrennt, nie
    /// einen Schlüssel. `cacheWriteTokens` nur, wenn der Anbieter sie meldet (Anthropic).
    public func llm(model: String, stats: ChatStats, toolCalls: [String]) {
        let selection = ModelSelection.parse(model)
        var f: [String: Any] = [
            "kind": "llm", "provider": selection.provider.rawValue, "model": selection.id, "promptTokens": stats.promptTokens,
            "cachedPromptTokens": stats.cachedPromptTokens, "outputTokens": stats.outputTokens,
            "promptMs": stats.promptMs, "evalMs": stats.evalMs, "loadMs": stats.loadMs, "toolCalls": toolCalls,
        ]
        if stats.cacheWriteTokens > 0 { f["cacheWriteTokens"] = stats.cacheWriteTokens }
        write(f)
    }

    /// Werte, die in keiner Zeile stehen dürfen (die eingesetzten MCP-Geheimnisse), längste zuerst.
    public func setRedactions(_ values: [String]) { redactions = values.sorted { $0.count > $1.count } }

    public func turnStarted() { write(["kind": "turn", "event": "start"]) }

    /// `reason`: done, maxSteps, cancelled, error; `steps`: LLM-Aufrufe des Zugs.
    public func turnEnded(reason: String, steps: Int) {
        write(["kind": "turn", "event": "end", "reason": reason, "steps": steps])
    }

    /// Was der Nutzer gesagt hat; `via` bei Antworten auf eine Rückfrage (voice, Sprechtaste+↩ z. B. „⌥ rechts+↩“, Esc).
    public func user(text: String, context: String = "", via: String? = nil) {
        var f: [String: Any] = ["kind": "user", "text": text]
        if !context.isEmpty { f["context"] = context }
        if let via { f["via"] = via }
        write(f)
    }

    public func assistant(text: String, toolCalls: [ToolCall]) {
        write(["kind": "assistant", "text": text, "toolCalls": toolCalls.map { c in
            ["id": c.id, "name": c.name, "arguments": Self.json(c.arguments)]
        }])
    }

    private static let order = OSAllocatedUnfairLock(initialState: 0)

    /// Reihenfolge zum Lesen (`seq`): Mikrosekunden seit 1970, im Prozess streng steigend, über Prozesse hinweg nach Zeit
    /// sortierbar. Wer eine Zeile erst später schreibt, holt die Nummer vorher (Freigabe: beim Fragen, nicht nach der Antwort).
    public static func nextSeq() -> Int {
        let now = Int(Date().timeIntervalSince1970 * 1_000_000)
        return order.withLock { last in
            last = max(last + 1, now)
            return last
        }
    }

    /// `level`: Modus zum Zeitpunkt der Einstufung (ask, auto, bypass; ältere Zeilen normal, noQuestions).
    public func approval(summary: String, reason: String? = nil, answer: String, said: String? = nil, seq: Int? = nil,
                         level: String = ApprovalLevel.auto.rawValue) {
        var f: [String: Any] = ["kind": "approval", "summary": summary, "asked": reason != nil, "answer": answer, "level": level]
        if let reason { f["reason"] = reason }
        if let said { f["said"] = said }
        write(f, seq: seq)
    }

    /// Prüfer in „Auto“ (Freiheit-Design A3): Werkzeug, Entscheidung, Grund, Dauer, Modell, bei `ask` ohne Urteil der Fehler.
    public func judge(tool: String, verdict v: JudgeVerdict) {
        let selection = ModelSelection.parse(v.model)
        var f: [String: Any] = ["kind": "judge", "tool": tool, "decision": v.decision.rawValue, "reason": v.reason, "ms": v.ms,
                                "provider": selection.provider.rawValue, "model": selection.id]
        if let failure = v.failure { f["failure"] = failure }
        write(f)
    }

    public func tool(_ call: ToolCall, result: ToolResult, ms: Int) {
        var f: [String: Any] = [
            "kind": "tool", "name": call.name, "ms": ms, "ok": !result.isError, "result": result.text,
            "arguments": Self.json(call.arguments),
        ]
        if !result.images.isEmpty { f["images"] = result.images.count }
        write(f)
    }

    private static func json(_ value: JSONValue) -> Any {
        (try? value.encoded()).flatMap { try? JSONSerialization.jsonObject(with: $0, options: .fragmentsAllowed) } ?? NSNull()
    }

    private func redacted(_ value: Any) -> Any {
        switch value {
        case let s as String: SecretMask.maskQueries(SecretMask.redact(s, values: redactions))
        case let a as [Any]: a.map(redacted)
        case let d as [String: Any]: d.mapValues(redacted)
        default: value
        }
    }

    /// Ein Skript-Tool-Lauf: Tool, Exit-Code (nil: Signal, Zeitlimit, nicht gestartet), Ausgang, Dauer, Größe der Ausgaben.
    /// Argumente und gekürzte Ausgabe stehen in der `tool`-Zeile desselben Aufrufs.
    public func script(name: String, exit: Int?, ms: Int, status: String, stdoutBytes: Int, stderrBytes: Int) {
        var f: [String: Any] = ["kind": "script", "name": name, "ms": ms, "status": status, "stdoutBytes": stdoutBytes, "stderrBytes": stderrBytes]
        if let exit { f["exit"] = exit }
        write(f)
    }

    /// Spracherkennung (`stt`) oder Vorlesen (`tts`): Engine, Host (nur bei Endpunkten), Dauer, Ausgang. Nie Text, Audio oder Schlüssel.
    /// `interim`: Zwischenanfragen der Aufnahme (Endpunkt mit Zwischentext), nur als Zahl.
    public func voice(_ kind: String, engine: String, host: String?, ms: Int, status: String, interim: Int? = nil) {
        var f: [String: Any] = ["kind": kind, "engine": engine, "ms": ms, "status": status]
        if let host { f["host"] = host }
        if let interim { f["interim"] = interim }
        write(f)
    }

    /// Schutz gegen erfundene Aktionen: Antwort zurückgehalten (`retry`: das Modell bekommt einen Hinweis, sonst Fehler).
    public func actionGuard(claim: String, retry: Bool) {
        write(["kind": "guard", "claim": claim, "action": retry ? "retry" : "failed"])
    }

    /// Wache (`WatchScheduler`): `event` start, fire (Erinnerung), check (Dauer, Tokens, Treffer oder Fehler), stop, end (Grund).
    public func watch(_ event: String, _ w: Watch, _ fields: [String: JSONValue] = [:]) {
        var f: [String: Any] = ["kind": "watch", "event": event, "id": w.id, "title": w.title, "watchKind": w.kind.rawValue]
        for (key, value) in fields { f[key] = Self.json(value) }
        write(f)
    }

    /// Beleg eines Nutzer-Zugs oder einer Prüfung einer Wache (`RunReceipt`): eine Zeile `receipt` am Ende, nie Argumente.
    public func receipt(_ r: RunReceipt) {
        var f: [String: Any] = [
            "kind": "receipt", "provider": r.provider, "model": r.model, "think": r.think, "level": r.level, "end": r.end,
            "writes": r.writes.map { w -> [String: Any] in
                var o: [String: Any] = ["tool": w.tool, "auth": w.authorization.rawValue, "ok": w.ok]
                if let e = w.evidence { o["evidence"] = e }
                if let j = w.judge { o["judge"] = j }
                return o
            },
        ]
        switch r.trigger {
        case .talk(let key): f["trigger"] = "talk"; f["key"] = key
        case .watch(let id, let title): f["trigger"] = "watch"; f["watchId"] = id; f["title"] = title
        case .other(let what): f["trigger"] = what
        }
        write(f)
    }

    /// Zeit vom Loslassen der Sprechtaste bis zum ersten Wort der Antwort.
    public func firstWord(ms: Int) {
        write(["kind": "firstWord", "ms": ms])
    }

    public func prune(olderThanDays days: Int = 7) {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now())
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for url in files {
            let name = url.lastPathComponent
            guard name.hasPrefix("trace-"), name.hasSuffix(".jsonl"),
                let day = Self.dayFormatter().date(from: String(name.dropFirst(6).dropLast(6))),
                let age = cal.dateComponents([.day], from: day, to: today).day, age > days
            else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    private static func dayFormatter() -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }

    private func write(_ fields: [String: Any], seq: Int? = nil) {
        guard enabled else { return }
        let date = now()
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var line = fields.mapValues(redacted)
        line["t"] = iso.string(from: date)
        line["seq"] = seq ?? Self.nextSeq()
        do {
            var data = try JSONSerialization.data(withJSONObject: line, options: [.sortedKeys])
            data.append(0x0A)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("trace-\(Self.dayFormatter().string(from: date)).jsonl")
            if !FileManager.default.fileExists(atPath: url.path) {
                // Neue Datei = neuer Tag (oder erster Eintrag): dann auch Altes löschen. Nur der Nutzer darf lesen (Bildschirmtext).
                prune()
                guard FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                return
            }
            let h = try FileHandle(forWritingTo: url)
            defer { try? h.close() }
            try h.seekToEnd()
            try h.write(contentsOf: data)
        } catch {
            logger.error("Messprotokoll nicht geschrieben: \(error.localizedDescription, privacy: .public)")
        }
    }
}
