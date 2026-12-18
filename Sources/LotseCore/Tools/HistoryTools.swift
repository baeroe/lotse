import Foundation

/// Werkzeug `read_history` (Gedächtnis/Verlauf-Design, Abschnitt 4): ältere Nachrichten mit Zeitstempel. Zählt wie Lesen
/// (frei). Fremdinhalt nur, wenn ein gelesener Eintrag selbst markiert ist (Freiheit-Design A1); dann wird er auch gerahmt.
public struct HistoryTools: ToolProvider {
    public static let maxCount = 20
    private let history: ConversationHistory
    private let timeZone: TimeZone

    public init(history: ConversationHistory, timeZone: TimeZone = .current) {
        self.history = history
        self.timeZone = timeZone
    }

    public func specs() async -> [ToolSpec] {
        [
            ToolSpec(
                name: "read_history",
                description: "Reads older messages of the conversation (user and assistant) with timestamps, oldest first. The last \(ConversationHistory.window) are already in the conversation.",
                parameters: .object(["type": .string("object"), "properties": .object([
                    "before": .object(["type": .string("integer"), "description": .string(
                        "How many of the newest messages to skip, counted from the end. Default \(ConversationHistory.window).")]),
                    "count": .object(["type": .string("integer"), "description": .string(
                        "How many messages, 1 to \(Self.maxCount). Default \(Self.maxCount).")]),
                ])]),
                readOnly: true),
        ]
    }

    public func describe(_ call: ToolCall) async -> ActionDescription {
        switch Self.arguments(call) {
        case .success: ActionDescription(kind: .look, summary: L("Lese den Verlauf"))
        case .failure(let e): ActionDescription(kind: .invalid, summary: e.text)
        }
    }

    public func run(_ call: ToolCall) async -> ToolResult {
        let before: Int, count: Int
        switch Self.arguments(call) {
        case .failure(let e): return .error(e.text)
        case .success(let v): (before, count) = v
        }
        let page = await history.page(before: before, count: count)
        guard !page.entries.isEmpty else {
            return .ok("No older messages (\(page.total) in total).")
        }
        let newest = before + 1, oldest = before + page.entries.count
        let header = "Messages \(newest) to \(oldest) from the end (of \(page.total)), oldest first:"
        let lines = page.entries.map { e in
            "[\(stamp(e.time))] \(e.role == .user ? "User" : "Assistant"): \"\(ForeignText.line(e.text, limit: 1000))\""
        }
        let foreign = page.entries.contains(where: \.foreign)
        return .ok(([header] + lines).joined(separator: "\n"), observation: foreign, foreignText: foreign)
    }

    private func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }

    private struct Invalid: Error { let text: String }

    private static func arguments(_ call: ToolCall) -> Result<(before: Int, count: Int), Invalid> {
        func integer(_ key: String, default value: Int, in range: ClosedRange<Int>) -> Result<Int, Invalid> {
            guard let raw = call.arguments[key], raw != .null else { return .success(value) }
            // Manche Modelle schicken Zahlen als Text („5“).
            let d = raw.doubleValue ?? raw.stringValue.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard let d, let i = Int(exactly: d), range.contains(i) else {
                let bound = range.upperBound == Int.max ? "from \(range.lowerBound)" : "from \(range.lowerBound) to \(range.upperBound)"
                return .failure(Invalid(text: ToolError.invalidArguments("read_history", [.range(key, "an integer \(bound)", got: raw)])))
            }
            return .success(i)
        }
        if case .object = call.arguments {} else if call.arguments != .null {
            return .failure(Invalid(text: ToolError.notAnObject("read_history", got: call.arguments)))
        }
        return integer("before", default: ConversationHistory.window, in: 0...Int.max).flatMap { before in
            integer("count", default: maxCount, in: 1...maxCount).map { (before, $0) }
        }
    }
}
