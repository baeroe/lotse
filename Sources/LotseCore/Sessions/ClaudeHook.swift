import Foundation

/// Ein Hook-Ereignis von Claude Code (Design-Nachtrag Leitstelle, Abschnitt 2), wie es `Lotse hook claude` an den Socket
/// schickt (`{"claude": {…}}`). Alles Fremde ist gekürzt; bereinigt wird bei der Anzeige.
public struct ClaudeHookEvent: Equatable, Sendable {
    public enum Name: String, CaseIterable, Sendable {
        case sessionStart = "SessionStart", userPromptSubmit = "UserPromptSubmit", permissionRequest = "PermissionRequest"
        case postToolUse = "PostToolUse", postToolUseFailure = "PostToolUseFailure", stop = "Stop", stopFailure = "StopFailure"
        case interrupt = "Interrupt", sessionEnd = "SessionEnd"
    }

    /// Eine Frage aus `AskUserQuestion`.
    public struct Question: Equatable, Sendable {
        public var question: String
        public var header: String?
        public var options: [String]
        public var multiSelect: Bool

        public init(question: String, header: String? = nil, options: [String], multiSelect: Bool = false) {
            self.question = question; self.header = header; self.options = options; self.multiSelect = multiSelect
        }
    }

    public static let maxPreview = 300, maxQuestion = 500, maxOption = 120, maxQuestions = 4, maxOptions = 4
    public static let maxMessage = 2000, maxShort = 300, maxToolInput = 64 * 1024, maxHookInput = 256 * 1024

    public var event: Name
    public var sessionID: String
    public var cwd: String?
    /// Gesetzt, wenn ein Subagent das Ereignis auslöst (dessen Dialog erscheint erst nach dem Hook: nie halten).
    public var agentID: String?
    public var toolName: String?
    /// Befehl, Datei oder Adresse des Werkzeugs.
    public var preview: String?
    public var questions: [Question]
    /// Das ganze `tool_input` von `AskUserQuestion` (für die Antwort), sonst nil.
    public var toolInput: JSONValue?
    /// `last_assistant_message` bei `Stop`.
    public var message: String?
    public var error: String?
    public var reason: String?
    public var source: String?
    /// Der Hook wartet auf eine Antwort (nur `PermissionRequest` der Hauptsitzung).
    public var hold: Bool
    public var location: SessionLocation

    public init(event: Name, sessionID: String, cwd: String? = nil, agentID: String? = nil, toolName: String? = nil, preview: String? = nil,
                questions: [Question] = [], toolInput: JSONValue? = nil, message: String? = nil, error: String? = nil, reason: String? = nil,
                source: String? = nil, hold: Bool = false, location: SessionLocation = SessionLocation()) {
        self.event = event; self.sessionID = sessionID; self.cwd = cwd; self.agentID = agentID; self.toolName = toolName
        self.preview = preview; self.questions = questions; self.toolInput = toolInput; self.message = message; self.error = error
        self.reason = reason; self.source = source; self.hold = hold; self.location = location
    }

    /// Eine Frage, die Lotse beantworten kann (`AskUserQuestion` mit genau einer Frage ohne Mehrfachauswahl).
    public var isQuestion: Bool { toolName == "AskUserQuestion" && !questions.isEmpty }

    // MARK: Hook-Seite

    /// Aus der Eingabe von Claude Code (stdin des Hooks) und der Umgebung. nil: nichts zu melden (kaputt, fremde Sitzungs-ID,
    /// kopflos wie `claude -p`).
    public static func fromHook(_ name: Name, input: Data, environment env: [String: String], ppid: Int32,
                                tty: (Int32) -> String?) -> ClaudeHookEvent? {
        guard input.count <= maxHookInput, case .object(let o)? = try? JSONValue.parse(input),
              let id = o["session_id"]?.stringValue, AgentSession.validID(id) else { return nil }
        // Kopflose Läufe (`claude -p`, SDK) beobachtet Lotse nicht.
        if let entry = env["CLAUDE_CODE_ENTRYPOINT"], entry != "cli" { return nil }
        if env["CLAUDE_CODE_SESSION_ATTENDED"] == "0" { return nil }
        func text(_ v: JSONValue?, _ limit: Int) -> String? {
            guard let s = v?.stringValue, !s.isEmpty else { return nil }
            return String(s.prefix(limit))
        }
        var e = ClaudeHookEvent(event: name, sessionID: id)
        e.cwd = text(o["cwd"], 1000)
        e.agentID = text(o["agent_id"], 128)
        e.toolName = text(o["tool_name"], 80)
        let input = o["tool_input"]?.objectValue
        e.preview = text(input?["command"] ?? input?["file_path"] ?? input?["notebook_path"] ?? input?["url"] ?? input?["pattern"], maxPreview)
        if e.toolName == "AskUserQuestion", let input {
            e.questions = (input["questions"]?.arrayValue ?? []).prefix(maxQuestions).compactMap { q in
                guard let q = q.objectValue, let question = text(q["question"], maxQuestion) else { return nil }
                let options = (q["options"]?.arrayValue ?? []).prefix(maxOptions).compactMap { text($0.objectValue?["label"] ?? $0, maxOption) }
                return Question(question: question, header: text(q["header"], 60), options: options, multiSelect: q["multiSelect"]?.boolValue ?? false)
            }
            if let raw = try? JSONValue.object(input).encoded(), raw.count <= maxToolInput { e.toolInput = .object(input) }
        }
        e.message = text(o["last_assistant_message"], maxMessage)
        e.error = text(o["error"] ?? o["error_message"], maxShort)
        e.reason = text(o["reason"], 80)
        e.source = text(o["source"], 40)
        e.hold = name == .permissionRequest && e.agentID == nil
        let pid = env["CLAUDE_PID"].flatMap(Int32.init) ?? ppid
        e.location = SessionLocation.from(environment: env, pid: pid, tty: tty(pid))
        return e
    }

    // MARK: Socket

    /// `{"claude": {…}}` als Zeile.
    public var line: Data {
        var o: [String: JSONValue] = ["event": .string(event.rawValue), "session_id": .string(sessionID), "hold": .bool(hold)]
        func put(_ k: String, _ v: String?) { if let v { o[k] = .string(v) } }
        put("cwd", cwd); put("agent_id", agentID); put("tool_name", toolName); put("preview", preview)
        put("message", message); put("error", error); put("reason", reason); put("source", source)
        if !questions.isEmpty {
            o["questions"] = .array(questions.map { q in
                var j: [String: JSONValue] = ["question": .string(q.question), "options": .array(q.options.map(JSONValue.string)),
                                              "multiSelect": .bool(q.multiSelect)]
                if let h = q.header { j["header"] = .string(h) }
                return .object(j)
            })
        }
        if let toolInput { o["tool_input"] = toolInput }
        if !location.isEmpty { o["location"] = location.json }
        return ((try? JSONValue.object(["claude": .object(o)]).encoded()) ?? Data()) + Data([10])
    }

    /// Streng am Socket: nur bekannte Felder mit dem richtigen Typ und in den Grenzen.
    static func parse(_ value: JSONValue) -> Result<ClaudeHookEvent, NoticeSocketServer.Problem> {
        typealias P = NoticeSocketServer.Problem
        guard case .object(let o) = value else { return .failure(P(text: "claude must be an object")) }
        let known: Set<String> = ["event", "session_id", "hold", "cwd", "agent_id", "tool_name", "preview", "message", "error", "reason",
                                  "source", "questions", "tool_input", "location"]
        if let k = o.keys.sorted().first(where: { !known.contains($0) }) { return .failure(P(text: "unknown field \(Notice.source(k))")) }
        guard let raw = o["event"]?.stringValue, let name = Name(rawValue: raw) else { return .failure(P(text: "unknown event")) }
        guard let id = o["session_id"]?.stringValue, AgentSession.validID(id) else { return .failure(P(text: "session_id is invalid")) }
        var e = ClaudeHookEvent(event: name, sessionID: id)
        func text(_ k: String, _ limit: Int) throws(P) -> String? {
            switch o[k] {
            case nil, .null?: return nil
            case .string(let s)? where s.count <= limit: return s
            default: throw P(text: "\(k) must be a string up to \(limit) characters")
            }
        }
        do throws(P) {
            e.cwd = try text("cwd", 1000); e.agentID = try text("agent_id", 128); e.toolName = try text("tool_name", 80)
            e.preview = try text("preview", maxPreview); e.message = try text("message", maxMessage); e.error = try text("error", maxShort)
            e.reason = try text("reason", 80); e.source = try text("source", 40)
        } catch {
            return .failure(error)
        }
        switch o["hold"] {
        case nil: break
        case .bool(let b)?: e.hold = b && name == .permissionRequest && e.agentID == nil
        default: return .failure(P(text: "hold must be a boolean"))
        }
        if let qs = o["questions"] {
            guard let list = qs.arrayValue, list.count <= maxQuestions else { return .failure(P(text: "questions is invalid")) }
            for q in list {
                guard let q = q.objectValue, Set(q.keys).isSubset(of: ["question", "header", "options", "multiSelect"]),
                      let question = q["question"]?.stringValue, question.count <= maxQuestion,
                      let options = q["options"]?.arrayValue, options.count <= maxOptions else { return .failure(P(text: "questions is invalid")) }
                let labels = options.compactMap(\.stringValue).filter { $0.count <= maxOption }
                guard labels.count == options.count else { return .failure(P(text: "questions is invalid")) }
                let header = q["header"]?.stringValue.map { String($0.prefix(60)) }
                e.questions.append(Question(question: question, header: header, options: labels, multiSelect: q["multiSelect"]?.boolValue ?? false))
            }
        }
        if let input = o["tool_input"] {
            guard case .object = input, let raw = try? input.encoded(), raw.count <= maxToolInput else { return .failure(P(text: "tool_input is invalid")) }
            e.toolInput = input
        }
        if let loc = o["location"] {
            guard let l = SessionLocation.parse(loc) else { return .failure(P(text: "location is invalid")) }
            e.location = l
        }
        return .success(e)
    }
}

/// Was der Hook auf stdout ausgibt (Abschnitt 6). Lotse entscheidet nie selbst: `release` heißt „keine Entscheidung“, das
/// Terminal fragt weiter.
public enum ClaudeHookReply {
    public static let release = "{}"

    public static func permission(allow: Bool) -> String {
        var decision: [String: JSONValue] = ["behavior": .string(allow ? "allow" : "deny")]
        if !allow { decision["message"] = .string("The user declined this in Lotse.") }
        return encode(decision)
    }

    /// Antwort auf eine Frage: `allow` mit dem ursprünglichen `tool_input` plus `answers: {"<Frage>": "<Label>"}`.
    public static func answer(toolInput: JSONValue, question: String, label: String) -> String? {
        guard var input = toolInput.objectValue else { return nil }
        var answers = input["answers"]?.objectValue ?? [:]
        answers[question] = .string(label)
        input["answers"] = .object(answers)
        return encode(["behavior": .string("allow"), "updatedInput": .object(input)])
    }

    private static func encode(_ decision: [String: JSONValue]) -> String {
        let out = JSONValue.object(["hookSpecificOutput": .object(["hookEventName": .string("PermissionRequest"), "decision": .object(decision)])])
        return (try? out.encoded()).map { String(decoding: $0, as: UTF8.self) } ?? release
    }
}

/// `Lotse hook claude --event <Name>`: ein Befehl für alle Hook-Ereignisse von Claude Code. Liest das Hook-JSON von stdin, schickt
/// es an den laufenden Lotse und gibt bei `PermissionRequest` dessen Antwort aus (sonst `{}`). Endet immer mit Exit 0 (ein
/// Exit 2 würde Claude Code blockieren) und schreibt nie etwas anderes als die Antwort auf stdout.
public enum ClaudeHookCommand {
    /// So lange hält Lotse eine Freigabe der Hauptsitzung höchstens (danach `{}`); der Hook wartet etwas länger.
    public static let holdSeconds = 600
    public static let readTimeout = holdSeconds + 30
    /// Zeitlimit im Hook-Eintrag von Claude Code.
    public static let hookTimeout = holdSeconds + 60

    public static let usage = """
        Usage: Lotse hook claude --event <SessionStart|UserPromptSubmit|PermissionRequest|PostToolUse|PostToolUseFailure|Stop|StopFailure|Interrupt|SessionEnd>
        Called by Claude Code hooks (set up with: Lotse hooks install claude). Reads the hook input from stdin and tells Lotse.

        """

    /// `exchange`: schickt die Zeile und liefert die Antwortzeile (nil: Lotse läuft nicht oder antwortet nicht).
    public static func run(_ args: [String], stdin: () -> Data, environment: [String: String], ppid: Int32, tty: (Int32) -> String?,
                           exchange: (Data, Int) -> String?) -> NotifyCommand.Output {
        if args == ["--help"] || args == ["-h"] { return NotifyCommand.Output(stdout: usage) }
        guard args.count == 3, args[0] == "claude", args[1] == "--event", let name = ClaudeHookEvent.Name(rawValue: args[2]) else {
            return NotifyCommand.Output(stderr: "Lotse hook: unknown arguments.\n\(usage)")
        }
        let isRequest = name == .permissionRequest
        let silent = NotifyCommand.Output(stdout: isRequest ? ClaudeHookReply.release + "\n" : "")
        guard let event = ClaudeHookEvent.fromHook(name, input: stdin(), environment: environment, ppid: ppid, tty: tty) else { return silent }
        guard let answer = exchange(event.line, event.hold ? readTimeout : 3) else { return silent }
        guard isRequest, event.hold, Self.isDecision(answer) else { return silent }
        return NotifyCommand.Output(stdout: answer + "\n")
    }

    /// Nur eine Entscheidung im Format von `ClaudeHookReply` geht an Claude Code weiter.
    static func isDecision(_ answer: String) -> Bool {
        guard case .object(let o)? = try? JSONValue.parse(Data(answer.utf8)), o.count == 1,
              let out = o["hookSpecificOutput"]?.objectValue, out["hookEventName"]?.stringValue == "PermissionRequest",
              let behavior = out["decision"]?.objectValue?["behavior"]?.stringValue else { return false }
        return behavior == "allow" || behavior == "deny"
    }
}
