import Foundation

/// Werkzeuge `watch_start`, `watch_list`, `watch_stop` (Toolkit-Design, Nachtrag „Wachen“). Start und Stopp schreiben nichts
/// außerhalb von Lotse: nur angekündigt (`ActionKind.watch`), aber nicht lesend, damit der Schutz gegen erfundene Aktionen
/// „Ich erinnere dich …“ nach einem gelungenen Start annimmt.
public struct WatchTools: ToolProvider {
    public static let start = "watch_start"
    public static let list = "watch_list"
    public static let stop = "watch_stop"
    public static let names: Set<String> = [start, list, stop]

    private let scheduler: WatchScheduler
    /// Der laufende Zug hat Fremdinhalt gelesen: die neue Wache gilt als markiert.
    private let isTainted: @Sendable () async -> Bool

    public init(scheduler: WatchScheduler, isTainted: @escaping @Sendable () async -> Bool) {
        self.scheduler = scheduler
        self.isTainted = isTainted
    }

    public func specs() async -> [ToolSpec] {
        func prop(_ type: String, _ description: String, enum values: [String]? = nil) -> JSONValue {
            var o: [String: JSONValue] = ["type": .string(type), "description": .string(description)]
            if let values { o["enum"] = .array(values.map(JSONValue.string)) }
            return .object(o)
        }
        return [
            ToolSpec(name: Self.start, description: "Starts one watch that runs in the background while the user does other things: a reminder at fixed intervals, or a check with your read-only tools that tells the user when something happens. Call it once per request. Decide kind and end once from the user's words; afterwards only the clock and the count decide. Without ends_at: until ends after 2 hours, every and reminder at 23:00. At most 24 hours and 10 watches. Active watches are listed in the user message ([Watches: …] or [Wachen: …]); to stop one, use watch_stop, not this tool or another tool.",
                     parameters: .object(["type": .string("object"), "properties": .object([
                         "kind": prop("string", "until: the default for a check (\"tell me when …\", \"sag Bescheid, wenn …\"): check until the first hit, tell the user once, then end. every: only if the user says each time or every time (\"jedes Mal\", \"immer wenn\"): keep checking, tell the user every new hit. How often to check (\"every 5 minutes\", \"alle 5 Minuten\") is interval_minutes, not kind every. reminder: no check, just tell the user the message at every interval.", enum: WatchKind.allCases.map(\.rawValue)),
                         "title": prop("string", "Short name the user can refer to, in the user's language, e.g. \"Water\" or \"Mail from Ada\""),
                         "check": prop("string", "For until and every: what to check, as an instruction to yourself, naming the tool to use"),
                         "message": prop("string", "What to tell the user, in the user's language. Required for reminder; optional otherwise"),
                         "interval_minutes": prop("integer", "Minutes between runs, 1 to 1440"),
                         "ends_at": prop("string", "Optional end: local time HH:MM (today, or tomorrow if already past) or an ISO 8601 date-time"),
                         "max_count": prop("integer", "Optional: end after this many reminders or hits"),
                     ]), "required": .array(["kind", "title", "interval_minutes"].map(JSONValue.string))])),
            ToolSpec(name: Self.list, description: "Lists the active watches with id, title, kind, interval, next run and end.",
                     parameters: .object(["type": .string("object"), "properties": .object([:])]), readOnly: true),
            ToolSpec(name: Self.stop, description: "Stops watches: one by id or title, or all. Use it whenever the user wants an active watch or reminder to stop (\"stop the water\", \"hör mit dem Wasser auf\"); active watches and their titles are listed in the user message ([Watches: …] or [Wachen: …]).",
                     parameters: .object(["type": .string("object"), "properties": .object([
                         "id": prop("string", "Id from watch_start or watch_list"),
                         "title": prop("string", "Title of the watch (case-insensitive)"),
                         "all": prop("boolean", "true stops all watches"),
                     ])])),
        ]
    }

    public func describe(_ call: ToolCall) async -> ActionDescription {
        switch call.name {
        case Self.start:
            switch await request(call) {
            case .failure(let r): return ActionDescription(kind: .invalid, summary: r.message)
            case .success(let r):
                return ActionDescription(kind: .watch, summary: r.kind == .reminder ? L("Richte die Erinnerung „%@“ ein", r.title)
                                                                                    : L("Richte die Wache „%@“ ein", r.title))
            }
        case Self.list:
            return ActionDescription(kind: .look, summary: L("Schaue in die Wachen"))
        case Self.stop:
            switch await selection(call) {
            case .failure(let r): return ActionDescription(kind: .invalid, summary: r.message)
            case .success(let (all, watches)):
                return ActionDescription(kind: .watch, summary: all ? L("Beende alle Wachen")
                                         : L("Beende die Wache „%@“", watches.map(\.title).joined(separator: ", ")))
            }
        default:
            return ActionDescription(kind: .invalid, summary: "Unknown tool: \(ForeignText.line(call.name))")
        }
    }

    public func run(_ call: ToolCall) async -> ToolResult {
        switch call.name {
        case Self.start:
            let r: WatchRequest
            switch await request(call) {
            case .failure(let f): return .error(f.message)
            case .success(let v): r = v
            }
            switch await scheduler.start(r, foreign: await isTainted()) {
            case .failure(let f): return .error(f.message)
            case .success(let w): return .ok(Self.summary(w, now: await scheduler.now, calendar: await scheduler.calendar))
            }
        case Self.list:
            return .ok(Self.listing(await scheduler.watches, now: await scheduler.now, calendar: await scheduler.calendar))
        case Self.stop:
            switch await selection(call) {
            case .failure(let f): return .error(f.message)
            case .success(let (_, watches)):
                let stopped = await scheduler.stop(watches.map(\.id))
                if stopped.isEmpty { return .ok("No active watches; nothing to stop.") }
                return .ok(stopped.count == 1 ? "Stopped the watch '\(stopped[0].title)' (\(stopped[0].id))."
                           : "Stopped \(stopped.count) watches: \(stopped.map { "'\($0.title)'" }.joined(separator: ", ")).")
            }
        default:
            return .error("Unknown tool: \(ForeignText.line(call.name))")
        }
    }

    private func request(_ call: ToolCall) async -> Result<WatchRequest, WatchRefusal> {
        WatchRequest.parse(call.arguments, timeZone: await scheduler.calendar.timeZone)
    }

    /// Welche Wachen `watch_stop` meint: `all` (auch ohne aktive), sonst `id`, sonst `title` (eindeutig).
    private func selection(_ call: ToolCall) async -> Result<(all: Bool, watches: [Watch]), WatchRefusal> {
        let active = await scheduler.watches
        let all = call.arguments["all"]?.boolValue ?? (call.arguments["all"]?.stringValue?.lowercased() == "true")
        if all { return .success((true, active)) }
        let known = active.isEmpty ? "There are no active watches."
            : "Active: \(active.map { "'\($0.title)' (\($0.id))" }.joined(separator: ", "))."
        if let id = call.arguments["id"]?.stringValue?.trimmingCharacters(in: .whitespaces).lowercased(), !id.isEmpty {
            guard let w = active.first(where: { $0.id == id }) else { return .failure(WatchRefusal("No active watch has the id \(ForeignText.line(id, limit: 20)). \(known) Use one of these ids or titles; do not guess.")) }
            return .success((false, [w]))
        }
        if let title = call.arguments["title"]?.stringValue, !title.trimmingCharacters(in: .whitespaces).isEmpty {
            let found = await scheduler.matching(title: title)
            if found.isEmpty { return .failure(WatchRefusal("No active watch matches '\(ForeignText.line(title, limit: 60))'. \(known)")) }
            if found.count > 1 {
                return .failure(WatchRefusal("'\(ForeignText.line(title, limit: 60))' matches several watches: \(found.map { "'\($0.title)' (\($0.id))" }.joined(separator: ", ")). Use the id."))
            }
            return .success((false, found))
        }
        return .failure(WatchRefusal(ToolError.invalidArguments(Self.stop, [.missing("id, title or all", "one of them; ids and titles are in the [Watches: …] line or come from watch_list")])))
    }

    /// „Watch 'Wasser' every 20 min until 23:00 (reminder). First at 08:32. Id: w1.“
    static func summary(_ w: Watch, now: Date, calendar: Calendar) -> String {
        var s = "Watch '\(w.title)' \(WatchTime.interval(w.interval)) until \(WatchTime.model(w.end, now: now, calendar: calendar))"
        if let max = w.maxCount { s += ", at most \(max) \(w.kind == .reminder ? "reminders" : "hits")" }
        s += " (\(w.kind.modelText)). First at \(WatchTime.model(w.nextRun, now: now, calendar: calendar)). Id: \(w.id)."
        return s
    }

    static func listing(_ watches: [Watch], now: Date, calendar: Calendar) -> String {
        guard !watches.isEmpty else { return "No active watches." }
        let lines = watches.map { w in
            let next = w.pending ? "waiting to run" : "next \(WatchTime.model(w.nextRun, now: now, calendar: calendar))"
            var line = "- \(w.id) '\(w.title)': \(w.kind.modelText), \(WatchTime.interval(w.interval)), \(next), until \(WatchTime.model(w.end, now: now, calendar: calendar))"
            if let max = w.maxCount { line += ", \(w.count) of \(max) done" }
            if let check = w.check { line += ". Check: \(check)" }
            if let message = w.message { line += ". Message: \(message)" }
            return line
        }
        return (["Active watches (\(watches.count)):"] + lines).joined(separator: "\n")
    }
}
