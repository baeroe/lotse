import Foundation
import LotseCore

public protocol MCPSession: Sendable {
    func listTools() async throws -> [ToolSpec]
    func callTool(name: String, arguments: JSONValue) async throws -> ToolResult
    func close() async
}

public protocol MCPConnecting: Sendable {
    /// `config` ist schon aufgelöst (enthält Geheimnisse: nie loggen).
    func connect(_ config: MCPServerConfig, environment: [String: String]) async throws -> any MCPSession
}
