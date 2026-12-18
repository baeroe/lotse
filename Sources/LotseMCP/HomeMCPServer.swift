import Foundation
import LotseCore
import MCP
import os

/// Lotse als MCP-Server (`Lotse --mcp`, V2 Aufgabe 10): stdio, ohne Oberfläche, Mikrofon und Modell. Reicht nur die
/// Werkzeuge aus `HomeTools` (Core) an das SDK weiter; Prüfen, Lesen und Schreiben passiert dort.
public enum HomeMCPServer {
    private static let log = Logger(subsystem: "dev.hauss.lotse", category: "mcp-server")

    /// Server mit allen Werkzeugen für `home`.
    public static func make(home: LotseHome, legacy: URL?, version: String = "0.1.0") async -> Server {
        let tools = HomeTools(home: home, legacy: legacy)
        let server = Server(name: HomeTools.serverName, version: version, instructions: HomeTools.instructions)
        for def in HomeTools.definitions {
            let schema: Value = (try? SDKSession.convert(def.inputSchema)) ?? ["type": "object"]
            let annotations = Tool.Annotations(readOnlyHint: def.readOnly, destructiveHint: def.readOnly ? nil : def.destructive,
                                               idempotentHint: def.readOnly ? nil : true, openWorldHint: false)
            let name = def.name
            await server.addTool(Tool(name: name, description: def.description, inputSchema: schema, annotations: annotations)) { args, _ in
                let json: JSONValue? = try? SDKSession.convert(args)
                let result = tools.call(name, arguments: json)
                if result.isError {
                    log.info("\(name, privacy: .public): abgelehnt")
                } else if !def.readOnly {
                    log.info("\(name, privacy: .public): ausgeführt")
                }
                return CallTool.Result(content: [.text(result.text)], isError: result.isError)
            }
        }
        return server
    }

    /// Läuft über stdin/stdout, bis stdin schließt.
    public static func run(home: LotseHome, legacy: URL?) async throws {
        log.info("Lotse-MCP-Server startet für \(home.root.path, privacy: .public)")
        let server = await make(home: home, legacy: legacy)
        do {
            try await server.start(transport: StdioTransport())
            try await server.waitUntilFinished()
        } catch {
            log.error("Lotse-MCP-Server beendet: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }
}
