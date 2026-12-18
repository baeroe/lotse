import Foundation
import LotseCore
import MCP
import Testing
@testable import LotseMCP

@Suite(.timeLimit(.minutes(1)))
struct SDKConnectorHTTPTests {
    /// Echter MCP-Server (SDK, zustandslos) hinter dem lokalen Test-Server; `/alt` leitet auf `/mcp` am selben Ursprung um.
    private func mcpServer() async throws -> (TinyHTTPServer, Server) {
        let transport = StatelessHTTPServerTransport(validators: [])
        let server = Server(name: "http", version: "1")
        await server.addTool(Tool(name: "echo", inputSchema: ["type": "object"])) { args, _ in .text(args["text"]?.stringValue ?? "") }
        try await server.start(transport: transport)
        let http = try TinyHTTPServer { request in
            guard request.path != "/alt" else {
                return HTTPResponse(statusCode: 307, headers: ["Location": "http://\(request.value(forHeader: "Host") ?? "")/mcp"])
            }
            return await transport.handleRequest(request)
        }
        return (http, server)
    }

    private func connect(_ url: String) async throws -> any MCPSession {
        let config = MCPServerConfig(name: "h", transport: .http(url: url, headers: ["X-Api-Key": "geheim"]))
        return try await SDKConnector(connectTimeout: .seconds(5)).connect(config, environment: [:])
    }

    @Test func connectsThroughGuardWithHeaders() async throws {
        let (http, server) = try await mcpServer()
        defer { Task { await server.stop() } }
        let s = try await connect("http://127.0.0.1:\(http.port)/mcp")
        let r = try await s.callTool(name: "echo", arguments: .object(["text": .string("hi")]))
        await s.close()
        #expect(r.text == "hi")
        let posts = http.requests.filter { $0.method == "POST" }
        #expect(!posts.isEmpty && posts.allSatisfy { $0.value(forHeader: "X-Api-Key") == "geheim" })
    }

    /// Gleicher Ursprung (Schema in anderer Schreibweise): der Redirect wird befolgt, Header bleiben.
    @Test func sameOriginRedirectIsFollowed() async throws {
        let (http, server) = try await mcpServer()
        defer { Task { await server.stop() } }
        let s = try await connect("HTTP://127.0.0.1:\(http.port)/alt")
        let r = try await s.callTool(name: "echo", arguments: .object(["text": .string("hi")]))
        await s.close()
        #expect(r.text == "hi")
        #expect(http.requests.contains { $0.path == "/alt" })
        #expect(http.requests.filter { $0.path == "/mcp" && $0.method == "POST" }.allSatisfy { $0.value(forHeader: "X-Api-Key") == "geheim" })
    }

    /// Header können eingesetzte Geheimnisse tragen: ein Redirect auf einen anderen Ursprung wird nicht befolgt.
    @Test func redirectToOtherOriginIsRefused() async throws {
        let target = try TinyHTTPServer(status: 200)
        let redirect = try TinyHTTPServer(status: 307, headers: ["Location": "http://127.0.0.1:\(target.port)/mcp"])
        await #expect(throws: (any Error).self) { _ = try await connect("http://127.0.0.1:\(redirect.port)/mcp") }
        #expect(redirect.requests.first?.value(forHeader: "X-Api-Key") == "geheim")
        #expect(target.requests.isEmpty)
    }

    @Test func originNormalizesCaseAndDefaultPorts() {
        let o = SameOriginGuard.origin
        #expect(o(URL(string: "HTTPS://Example.COM/a")!) == o(URL(string: "https://example.com:443/b?x")!))
        #expect(o(URL(string: "http://h/a")!) == o(URL(string: "http://h:80/")!))
        #expect(o(URL(string: "http://h/a")!) != o(URL(string: "https://h/a")!))
        #expect(o(URL(string: "http://h:8080/")!) != o(URL(string: "http://h:8081/")!))
    }
}
