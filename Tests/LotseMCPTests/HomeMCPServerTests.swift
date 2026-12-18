import Foundation
import LotseCore
import MCP
import Testing
@testable import LotseMCP

/// Ende zu Ende (V2 Aufgabe 10): das gebaute `Lotse` mit `--mcp` als Kindprozess, ein MCP-Client aus dem SDK spricht über
/// stdio mit ihm. `LOTSE_HOME` zeigt auf einen Temp-Ordner.
@Suite(.timeLimit(.minutes(1)))
final class HomeMCPServerTests {
    static let binary = SDKConnectorStdioTests.buildDir.appendingPathComponent("Lotse")
    static let built = FileManager.default.isExecutableFile(atPath: binary.path)

    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-mcp-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        ApprovedState.standard(LotseHome(root: root)).load(approveExisting: true) // wie nach dem ersten App-Start
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    private func connect() async throws -> SDKSession {
        let config = MCPServerConfig(name: "lotse", transport: .stdio(command: Self.binary.path, args: ["--mcp"],
                                                                      env: ["LOTSE_HOME": root.path]))
        let s = try await SDKConnector().connect(config, environment: ["PATH": "/usr/bin:/bin"])
        return try #require(s as? SDKSession)
    }

    /// Bei LaunchServices angemeldet ist nur, wer eine NSApplication (Menüleiste, Fenster) hat (`lsappinfo` nennt dann eine ASN).
    private static func registeredAsApp(_ pid: pid_t) throws -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/lsappinfo")
        p.arguments = ["find", "pid=\(pid)"]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        p.waitUntilExit()
        return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).contains("ASN:")
    }

    @Test(.enabled(if: built, "erst swift build")) func listWriteAndStatusOverStdio() async throws {
        let s = try await connect()
        let pid = try #require(s.process?.pid)
        let approvedBefore = try Data(contentsOf: root.appendingPathComponent("state/approved.json"))

        let tools = try await s.client.listTools().tools
        #expect(tools.map(\.name) == HomeTools.definitions.map(\.name))
        let write = try #require(tools.first { $0.name == "write_tool" })
        #expect(write.annotations.readOnlyHint == false && write.annotations.destructiveHint == true)
        #expect(tools.first { $0.name == "status" }?.annotations.readOnlyHint == true)
        #expect(write.inputSchema.objectValue?["additionalProperties"] == .bool(false))

        #expect(try await s.callTool(name: "list_tools", arguments: .object([:])).text.contains("\"tools\""))
        let toolMD = "---\nname: wetter\ndescription: Current weather for a city.\nargs:\n  city: {type: string, required: true}\nreadonly: true\n---\n"
        let written = try await s.callTool(name: "write_tool", arguments: .object([
            "name": .string("wetter"), "tool_md": .string(toolMD), "script": .string("#!/bin/sh\necho sunny\n"),
        ]))
        #expect(!written.isError)
        #expect(written.text.hasPrefix("Written. Waiting for confirmation in Lotse.") && written.text.contains("wetter"))
        #expect(FileManager.default.isExecutableFile(atPath: root.appendingPathComponent("tools/wetter/run.sh").path))

        let rejected = try await s.callTool(name: "write_tool", arguments: .object([
            "name": .string("kaputt"), "tool_md": .string("kein Kopf"), "script": .string("#!/bin/sh\n"),
        ]))
        #expect(rejected.isError && rejected.text.contains("TOOL.md is not valid"))
        #expect(!rejected.text.contains("Kopf"), "\(rejected.text)") // Gründe aus dem Katalog auf Englisch

        let status = try JSONValue.parse(Data(try await s.callTool(name: "status", arguments: .object([:])).text.utf8))
        #expect(status["tools"]?["waiting"] == .array([.string("wetter")]))

        #expect(try !Self.registeredAsApp(pid)) // kein Fenster, kein Menüleisten-Symbol
        #expect(try Data(contentsOf: root.appendingPathComponent("state/approved.json")) == approvedBefore)
        await s.close()

        // Die App sieht den Eintrag als wartend.
        let app = ApprovedState.standard(LotseHome(root: root))
        app.load(approveExisting: false)
        #expect(app.pending().map(\.id) == ["tool/wetter"])
    }

    /// `Lotse pack …` (V2 Aufgabe 11): gleiches Binary, ohne App; Ausgabe englisch, Exit-Code nach Ergebnis.
    @Test(.enabled(if: built, "erst swift build")) func packCommandLineWithoutApp() throws {
        func run(_ args: [String]) throws -> (Int32, String, String) {
            let p = Process()
            p.executableURL = Self.binary
            p.arguments = ["pack"] + args
            p.environment = ["LOTSE_HOME": root.path, "PATH": "/usr/bin:/bin", "HOME": root.path]
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            try p.run()
            let o = out.fileHandleForReading.readDataToEndOfFile(), e = err.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(decoding: o, as: UTF8.self), String(decoding: e, as: UTF8.self))
        }
        let list = try run(["list"])
        #expect(list.0 == 0 && list.1 == "No packs installed.\n", "\(list)")
        let usage = try run([])
        #expect(usage.0 == 2 && usage.2.contains("Usage: Lotse pack"))
        let missing = try run(["uninstall", "gibt-es-nicht"])
        #expect(missing.0 == 1 && missing.2.hasPrefix("error: No pack named"))
    }

    /// `Lotse hooks status` liest das Home aus `HOME` (Temp-Ordner), nie das echte: eine kaputte settings.json dort zeigt sich.
    @Test(.enabled(if: built, "erst swift build")) func hooksStatusUsesHOME() throws {
        let claude = root.appendingPathComponent(".claude", isDirectory: true)
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        try Data("kein json".utf8).write(to: claude.appendingPathComponent("settings.json"))
        let p = Process()
        p.executableURL = Self.binary
        p.arguments = ["hooks", "status", "claude"]
        p.environment = ["LOTSE_HOME": root.appendingPathComponent("lotse").path, "PATH": "/usr/bin:/bin", "HOME": root.path]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        let o = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        #expect(o.hasPrefix("claude: cannot change:") && o.contains("(~/.claude/settings.json)"), "\(o)")
    }
}
