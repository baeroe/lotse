import Foundation

/// Werkzeug `sessions` (Design-Nachtrag Sitzungen): die Agenten-Sitzungen auf diesem Mac, gleiche Reihenfolge wie die Pills.
/// Lesend und frei; Namen und Ordner kommen von außen, darum ist das Ergebnis Fremdinhalt.
public struct SessionTools: ToolProvider {
    private let sessions: @Sendable () async -> [AgentSession]
    private let now: @Sendable () -> Date
    private let timeZone: TimeZone
    private let home: String
    public static let maxListed = 20
    public static let name = "sessions"

    public init(sessions: @escaping @Sendable () async -> [AgentSession], now: @escaping @Sendable () -> Date = { Date() },
                timeZone: TimeZone = .current, home: String = NSHomeDirectory()) {
        self.sessions = sessions; self.now = now; self.timeZone = timeZone; self.home = home
    }

    public func specs() async -> [ToolSpec] {
        [
            ToolSpec(
                name: Self.name,
                description: "Lists the coding agent sessions on this Mac (Claude Code, Codex, pi and others in herdr) with their state "
                    + "(waiting for you, working, finished, ready, unknown), since when, and folder. Waiting ones first. "
                    + "Use it when the user asks what their agents are doing or which one needs them.",
                parameters: .object(["type": .string("object"), "properties": .object([:])]),
                readOnly: true),
        ]
    }

    public func describe(_ call: ToolCall) async -> ActionDescription {
        ActionDescription(kind: .look, summary: L("Sehe nach den Agenten"))
    }

    public func run(_ call: ToolCall) async -> ToolResult {
        // Namen und Ordner kommen von außen (Terminaltitel, Hooks): fremd und vom `ToolExecutor` gerahmt; ohne Sitzungen nur
        // Lotses eigener Satz.
        let list = await sessions()
        let text = Self.text(list, now: now(), timeZone: timeZone, home: home)
        return list.isEmpty ? .ok(text) : .ok(text, observation: true, foreignText: true)
    }

    /// `1. claude "lotse" – waiting for you since 21:50, folder "~/dev/lotse"`.
    public static func text(_ list: [AgentSession], now: Date, timeZone: TimeZone, home: String) -> String {
        guard !list.isEmpty else { return "No agent sessions known." }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let lines = list.prefix(maxListed).enumerated().map { i, s in
            let since = calendar.isDate(s.changed, inSameDayAs: now) ? WatchTime.clock(s.changed, calendar: calendar)
                : stamp(s.changed, timeZone: timeZone)
            let folder = s.folder.map { ", folder \"\(ForeignText.line(AgentSession.displayFolder($0, home: home), limit: 120))\"" } ?? ""
            return "\(i + 1). \(s.agent) \"\(ForeignText.line(s.name, limit: AgentSession.maxName))\" – \(s.state.modelText) since \(since)\(folder)"
        }
        let more = list.count > maxListed ? ["… and \(list.count - maxListed) more"] : []
        return (["Agent sessions (\(list.count)):"] + lines + more).joined(separator: "\n")
    }

    private static func stamp(_ date: Date, timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }
}
