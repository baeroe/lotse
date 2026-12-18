import Foundation

/// Werkzeug `open_settings(tab)`: holt Lotses Einstellungsfenster nach vorn, auf Wunsch mit einem Reiter. Ändert nichts,
/// nur angekündigt.
public struct SettingsTools: ToolProvider {
    public static let name = "open_settings"
    /// Reiter in der Reihenfolge des Fensters (`SettingsTab` in LotseMac hat dieselben Schlüssel).
    public static let tabs = ["general", "voice", "notices", "approvals", "memory", "log", "mcp", "skills", "tools", "packs", "permissions", "changes"]
    static func unknownTab(_ got: JSONValue) -> String {
        ToolError.invalidArguments(name, [.notAllowed("tab", tabs, got: got)], hint: "Use one of these tabs or leave tab out, and call \(name) again.")
    }

    private let open: @Sendable (String?) async -> Void

    /// `open`: nil = ohne bestimmten Reiter.
    public init(open: @escaping @Sendable (String?) async -> Void) { self.open = open }

    public func specs() async -> [ToolSpec] {
        [ToolSpec(name: Self.name, description: "Opens the settings window of this assistant, optionally on a tab.",
                  parameters: .object(["type": .string("object"), "properties": .object([
                      "tab": .object(["type": .string("string"), "enum": .array(Self.tabs.map(JSONValue.string)), "description": .string(
                          "Optional tab: general, voice (speech recognition and read-aloud), approvals (confirmations), memory, log, mcp (MCP servers), skills, tools (own script tools), packs, permissions, changes (changes waiting for confirmation)")]),
                  ])]))]
    }

    private static func tab(_ call: ToolCall) -> Result<String?, Refusal> {
        guard let raw = call.arguments["tab"] else { return .success(nil) }
        if raw == .null { return .success(nil) }
        guard let t = raw.stringValue?.trimmingCharacters(in: .whitespaces).lowercased() else { return .failure(Refusal(unknownTab(raw))) }
        if t.isEmpty { return .success(nil) }
        return tabs.contains(t) ? .success(t) : .failure(Refusal(unknownTab(raw)))
    }

    public func describe(_ call: ToolCall) async -> ActionDescription {
        if case .failure(let r) = Self.tab(call) { return ActionDescription(kind: .invalid, summary: r.message) }
        return ActionDescription(kind: .openApp, summary: L("Öffne die Einstellungen"))
    }

    public func run(_ call: ToolCall) async -> ToolResult {
        guard call.name == Self.name else { return .error("Unknown tool: \(ForeignText.line(call.name))") }
        switch Self.tab(call) {
        case .failure(let r): return .error(r.message)
        case .success(let t):
            await open(t)
            return .ok(t.map { "Settings opened on the tab \($0)." } ?? "Settings opened.")
        }
    }
}
