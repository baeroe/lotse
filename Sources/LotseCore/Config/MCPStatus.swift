import Foundation

public struct MCPServerStatus: Equatable, Sendable {
    public enum State: Equatable, Sendable { case off, connecting, connected(toolCount: Int), failed(String) }
    public var name: String
    public var state: State
    public var isExternal: Bool

    public init(name: String, state: State, isExternal: Bool) {
        self.name = name; self.state = state; self.isExternal = isExternal
    }
}

public struct MCPTestResult: Equatable, Sendable {
    public var ok: Bool
    public var toolCount: Int
    public var ms: Int
    public var message: String

    public init(ok: Bool, toolCount: Int, ms: Int, message: String) {
        self.ok = ok; self.toolCount = toolCount; self.ms = ms; self.message = message
    }
}

public protocol MCPStatusProviding: Sendable {
    func statuses() async -> [MCPServerStatus]
    func tools(of server: String) async -> [ToolSpec]
    func test(_ config: MCPServerConfig) async -> MCPTestResult
    var activeToolCount: Int { get async }
}
