import Foundation
import MCP

// Test-Server für SDKConnectorStdioTests und die Handprobe (stdio).
let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")!
let server = Server(name: "echo", version: "0.1.0")

await server.addTool(Tool(name: "echo", description: "Gibt den Text unverändert zurück.", inputSchema: [
    "type": "object", "properties": ["text": ["type": "string"]], "required": ["text"],
])) { args, _ in .text(args["text"]?.stringValue ?? "") }

await server.addTool(Tool(name: "image", description: "Liefert ein 1×1-PNG.", inputSchema: ["type": "object"])) { _, _ in
    CallTool.Result(content: [.image(png, mimeType: "image/png")])
}

await server.addTool(Tool(name: "env", description: "Wert einer Umgebungsvariable oder leer.", inputSchema: [
    "type": "object", "properties": ["name": ["type": "string"]], "required": ["name"],
])) { args, _ in .text(ProcessInfo.processInfo.environment[args["name"]?.stringValue ?? ""] ?? "") }

await server.addTool(Tool(name: "fail", description: "Scheitert immer.", inputSchema: ["type": "object"])) { _, _ in
    CallTool.Result(content: [.text("Absichtlicher Fehler.")], isError: true)
}

try await server.start(transport: StdioTransport())
try await server.waitUntilFinished()   // endet, wenn stdin schließt
