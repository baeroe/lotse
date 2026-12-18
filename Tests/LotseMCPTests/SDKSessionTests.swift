import Foundation
import LotseCore
import MCP
import Testing
@testable import LotseMCP

/// SDK-`Server` und Client im selben Prozess, kein Kindprozess.
struct SDKSessionTests {
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")!

    private func session() async throws -> (SDKSession, Server) {
        let server = Server(name: "test", version: "1")
        await server.addTool(Tool(name: "echo", description: "Gibt Text zurück",
                                  inputSchema: ["type": "object", "properties": ["text": ["type": "string"]]])) { args, _ in
            .text(args["text"]?.stringValue ?? "")
        }
        await server.addTool(Tool(name: "image", inputSchema: ["type": "object"])) { _, _ in
            CallTool.Result(content: [.image(Self.png, mimeType: "image/png")])
        }
        await server.addTool(Tool(name: "fail", inputSchema: ["type": "object"])) { _, _ in
            CallTool.Result(content: [.text("kaputt")], isError: true)
        }
        await server.addTool(Tool(name: "two", inputSchema: ["type": "object"])) { _, _ in
            CallTool.Result(content: [.text("eins"), .text("zwei")])
        }
        let (c, s) = InMemoryTransport.makePair()
        try await server.start(transport: s)
        let client = Client(name: "lotse", version: "0.1.0")
        try await client.connect(transport: c)
        return (SDKSession(client: client, process: nil), server)
    }

    @Test func listToolsConvertsSpecs() async throws {
        let (s, server) = try await session()
        defer { Task { await s.close(); await server.stop() } }
        let echo = try #require(try await s.listTools().first { $0.name == "echo" })
        #expect(echo.description == "Gibt Text zurück")
        #expect(echo.parameters == .object(["type": .string("object"), "properties": .object(["text": .object(["type": .string("string")])])]))
    }

    @Test func callEcho() async throws {
        let (s, server) = try await session()
        defer { Task { await s.close(); await server.stop() } }
        let r = try await s.callTool(name: "echo", arguments: .object(["text": .string("hi")]))
        #expect(r.text == "hi" && !r.isError)
    }

    @Test func imageContent() async throws {
        let (s, server) = try await session()
        defer { Task { await s.close(); await server.stop() } }
        let r = try await s.callTool(name: "image", arguments: .object([:]))
        #expect(r.images == [Self.png])
    }

    @Test func isErrorIsKept() async throws {
        let (s, server) = try await session()
        defer { Task { await s.close(); await server.stop() } }
        let r = try await s.callTool(name: "fail", arguments: .object([:]))
        #expect(r.isError && r.text == "kaputt")
    }

    @Test func textBlocksJoinedByNewline() async throws {
        let (s, server) = try await session()
        defer { Task { await s.close(); await server.stop() } }
        let r = try await s.callTool(name: "two", arguments: .object([:]))
        #expect(r.text == "eins\nzwei")
    }
}
