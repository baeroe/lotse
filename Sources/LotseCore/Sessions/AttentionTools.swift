import Foundation

/// Werkzeuge der Leitstelle (Design-Nachtrag Leitstelle, Abschnitt 7): `attention` liest „Das musst du tun“ und die Sitzungen
/// (fremd, gerahmt), `attention_jump` springt hin, `attention_dismiss` hakt ab, `attention_answer` antwortet Claude. Die Antwort
/// fragt in jedem Modus den Nutzer (`ActionKind.agentAnswer`): was das Modell vorschlägt, bestätigt der Nutzer an der Karte.
public struct AttentionTools: ToolProvider {
    public static let list = "attention", jump = "attention_jump", dismiss = "attention_dismiss", answer = "attention_answer"
    public static let names: Set<String> = [list, jump, dismiss, answer]
    public static let maxListed = 20

    /// Zugriff auf die Leitstelle (App: `Leitstelle`, Prüfstand: feste Liste).
    public struct Desk: Sendable {
        public var items: @Sendable () async -> [AttentionItem]
        public var sessions: @Sendable () async -> [AgentSession]
        /// Terminal der Sitzung nach vorn; false, wenn es keine gibt.
        public var jump: @Sendable (AttentionItem) async -> Bool
        public var dismiss: @Sendable (String) async -> Void
        /// nil = an Claude gegeben.
        public var answer: @Sendable (String, AttentionItem.Answer) async -> SessionBook.AnswerProblem?

        public init(items: @escaping @Sendable () async -> [AttentionItem], sessions: @escaping @Sendable () async -> [AgentSession],
                    jump: @escaping @Sendable (AttentionItem) async -> Bool, dismiss: @escaping @Sendable (String) async -> Void,
                    answer: @escaping @Sendable (String, AttentionItem.Answer) async -> SessionBook.AnswerProblem?) {
            self.items = items; self.sessions = sessions; self.jump = jump; self.dismiss = dismiss; self.answer = answer
        }
    }

    private let desk: Desk
    private let now: @Sendable () -> Date
    private let timeZone: TimeZone

    public init(desk: Desk, now: @escaping @Sendable () -> Date = { Date() }, timeZone: TimeZone = .current) {
        self.desk = desk; self.now = now; self.timeZone = timeZone
    }

    public func specs() async -> [ToolSpec] {
        func object(_ props: [String: JSONValue], required: [String] = []) -> JSONValue {
            var o: [String: JSONValue] = ["type": .string("object"), "properties": .object(props)]
            if !required.isEmpty { o["required"] = .array(required.map(JSONValue.string)) }
            return .object(o)
        }
        let id: JSONValue = .object(["type": .string("string"), "description": .string("Id of an entry from attention, e.g. a2")])
        return [
            ToolSpec(name: Self.list,
                     description: "Lists what the user's Claude Code sessions need from them (permissions, questions, errors, finished work, "
                        + "notices; each with an id and the possible answers) and what each session is doing. Use it when the user "
                        + "asks what their agents are doing or which one needs them. Lead with what needs the user; mention the rest only briefly.",
                     parameters: object([:]), readOnly: true),
            ToolSpec(name: Self.jump, description: "Brings the terminal of that entry's session to the front so the user can act there.",
                     parameters: object(["id": id], required: ["id"])),
            ToolSpec(name: Self.dismiss, description: "Removes a finished, failed or notice entry from the list (the user has seen it).",
                     parameters: object(["id": id], required: ["id"])),
            ToolSpec(name: Self.answer,
                     description: "Answers a waiting permission or question of a Claude Code session, only with an answer listed by "
                        + "attention and only when the user said so. The user always confirms it.",
                     parameters: object(["id": id, "answer": .object([
                         "type": .string("string"), "description": .string("allow, deny, or the number of an option, e.g. 2"),
                     ])], required: ["id", "answer"])),
        ]
    }

    private func item(_ call: ToolCall) async -> Result<AttentionItem, Failure> {
        guard let id = call.arguments["id"]?.stringValue, !id.isEmpty else {
            return .failure(Failure(ToolError.invalidArguments(call.name, [.missing("id", "an id from attention")])))
        }
        let items = await desk.items()
        guard let item = items.first(where: { $0.id == id }) else {
            return .failure(Failure("No open entry \"\(ForeignText.line(id, limit: 20))\". Call attention for the current ids; do not guess."))
        }
        return .success(item)
    }

    struct Failure: Error { let message: String; init(_ m: String) { message = m } }

    private func chosen(_ call: ToolCall, _ item: AttentionItem) -> Result<AttentionItem.Answer, Failure> {
        let keys = item.answers.map(\.key)
        guard item.canAnswer else {
            return .failure(Failure("This entry cannot be answered from Lotse. Use \(Self.jump) so the user can answer in the terminal."))
        }
        guard let raw = call.arguments["answer"]?.stringValue?.trimmingCharacters(in: .whitespaces).lowercased(),
              let answer = item.answers.first(where: { $0.key == raw }) else {
            return .failure(Failure(ToolError.invalidArguments(call.name, [.notAllowed("answer", keys, got: call.arguments["answer"])],
                                                               hint: "Use one of the listed answers, as the user said it.")))
        }
        return .success(answer)
    }

    public func describe(_ call: ToolCall) async -> ActionDescription {
        switch call.name {
        case Self.list:
            return ActionDescription(kind: .look, summary: L("Sehe nach den Agenten"))
        case Self.jump, Self.dismiss:
            switch await item(call) {
            case .failure(let f): return ActionDescription(kind: .invalid, summary: f.message)
            case .success(let item):
                return ActionDescription(kind: .attention, summary: call.name == Self.jump ? L("Springe zu Claude in %@", item.place)
                                                                                            : L("Hake ab: %@", item.title))
            }
        case Self.answer:
            switch await item(call) {
            case .failure(let f): return ActionDescription(kind: .invalid, summary: f.message)
            case .success(let item):
                switch chosen(call, item) {
                case .failure(let f): return ActionDescription(kind: .invalid, summary: f.message)
                case .success(let answer):
                    return ActionDescription(kind: .agentAnswer, summary: L("Antworte Claude in %@", item.place),
                                             text: L("Antwort: %@", AttentionList.label(answer)), title: item.title)
                }
            }
        default:
            return ActionDescription(kind: .invalid, summary: "Unknown tool: \(ForeignText.line(call.name))")
        }
    }

    public func run(_ call: ToolCall) async -> ToolResult {
        switch call.name {
        case Self.list:
            let items = await desk.items(), sessions = await desk.sessions()
            let text = Self.text(items: items, sessions: sessions, now: now(), timeZone: timeZone)
            return items.isEmpty && sessions.isEmpty ? .ok(text) : .ok(text, observation: true, foreignText: true)
        case Self.jump, Self.dismiss, Self.answer:
            let item: AttentionItem
            switch await self.item(call) {
            case .failure(let f): return .error(f.message)
            case .success(let v): item = v
            }
            if call.name == Self.jump {
                return await desk.jump(item) ? .ok("The terminal of \"\(item.place)\" is in front.")
                    : .error("Could not find the terminal of \"\(item.place)\". Tell the user; do not retry.")
            }
            if call.name == Self.dismiss {
                await desk.dismiss(item.id)
                return .ok("Removed \(item.id) from the list.")
            }
            switch chosen(call, item) {
            case .failure(let f): return .error(f.message)
            case .success(let answer):
                switch await desk.answer(item.id, answer) {
                case nil: return .ok("Sent \(answer.key) to Claude in \"\(item.place)\".")
                case .notOpen?: return .error("That entry is no longer open (answered in the terminal or gone). Nothing was sent.")
                case .notAnswerable?: return .error("This entry cannot be answered from Lotse. Nothing was sent; use \(Self.jump).")
                case .wrongAnswer?: return .error("That answer does not fit this entry. Nothing was sent.")
                }
            }
        default:
            return .error(ToolError.unknownTool(call.name, offered: Array(Self.names).sorted()))
        }
    }

    /// `Needs you (2):` je Eintrag `a1. <modelLine>`, darunter `Sessions (3):` mit Zustand und Zeile „was geht ab“.
    public static func text(items: [AttentionItem], sessions: [AgentSession], now: Date, timeZone: TimeZone) -> String {
        guard !items.isEmpty || !sessions.isEmpty else { return "No Claude Code sessions and nothing waiting." }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var lines = [items.isEmpty ? "Nothing needs the user right now." : "Needs the user (\(items.count)):"]
        lines += items.prefix(maxListed).map { "\($0.id). \($0.modelLine)" }
        if items.count > maxListed { lines.append("… and \(items.count - maxListed) more") }
        if !sessions.isEmpty {
            lines.append("Sessions (\(sessions.count)):")
            lines += sessions.prefix(maxListed).map { s in
                let since = calendar.isDate(s.changed, inSameDayAs: now) ? WatchTime.clock(s.changed, calendar: calendar) : "earlier"
                let doing = s.summary.map { ", doing: \"\(ForeignText.line($0, limit: 160))\"" } ?? ""
                return "- \"\(ForeignText.line(s.name, limit: AgentSession.maxName))\": \(s.state.modelText) since \(since)\(doing)"
            }
            if sessions.count > maxListed { lines.append("… and \(sessions.count - maxListed) more") }
        }
        return lines.joined(separator: "\n")
    }
}
