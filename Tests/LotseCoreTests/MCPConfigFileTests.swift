import Foundation
import Testing
@testable import LotseCore

@Suite struct MCPConfigFileTests {
    static let sample = """
    {"foo": 1, "mcpServers": {
      "tracker": {"command": "pnpm", "args": ["dlx","tracker-mcp"],
        "env": {"TRACKER_TOKEN": "${TRACKER_TOKEN}"}, "disabled": false,
        "disabledTools": ["manage-webhooks"], "autoApprove": ["search"], "timeout": 5},
      "notizen": {"url": "http://127.0.0.1:8765/mcp", "headers": {"Authorization": "Bearer ${NOTIZEN_KEY}"}}
    }}
    """

    func parse(_ s: String) throws -> MCPConfigFile { try MCPConfigFile.parse(Data(s.utf8)) }

    @Test func designExample() throws {
        let f = try parse(Self.sample)
        #expect(f.servers.map(\.name) == ["notizen", "tracker"])
        let w = f.servers[1]
        #expect(w.transport == .stdio(command: "pnpm", args: ["dlx", "tracker-mcp"], env: ["TRACKER_TOKEN": "${TRACKER_TOKEN}"]))
        #expect(w.disabledTools == ["manage-webhooks"] && w.autoApprove == ["search"] && !w.disabled)
        #expect(f.servers[0].transport == .http(url: "http://127.0.0.1:8765/mcp", headers: ["Authorization": "Bearer ${NOTIZEN_KEY}"]))
        #expect(!f.servers[0].isExternal)
        #expect(f.errors.isEmpty)
    }

    @Test func externalHost() throws {
        let f = try parse(#"{"mcpServers":{"a":{"url":"https://mcp.example.com/mcp"},"b":{"url":"http://localhost:1/x"},"c":{"url":"http://[::1]:1/x"}}}"#)
        #expect(f.servers.map(\.isExternal) == [true, false, false])
    }

    @Test func entryErrors() throws {
        let f = try parse(#"{"mcpServers":{"x":{"command":"a","url":"u"},"y":{},"ok":{"command":"a"}}}"#)
        #expect(f.errors["x"] == "Entweder command oder url, nicht beides.")
        #expect(f.errors["y"] == "command oder url fehlt.")
        #expect(f.servers.map(\.name) == ["ok"])
    }

    @Test func emptyAndInvalid() throws {
        for s in ["{}", #"{"mcpServers":{}}"#] {
            let f = try parse(s)
            #expect(f.servers.isEmpty && f.errors.isEmpty)
        }
        #expect(MCPConfigFile.empty.servers.isEmpty)
        #expect(throws: (any Error).self) { try parse(#"{"mcpServers":{"#) }
    }

    @Test func unknownKeysSurvive() throws {
        var f = try parse(Self.sample)
        f.setDisabled("tracker", true)
        let g = try MCPConfigFile.parse(f.encoded())
        #expect(g.servers[1].disabled)
        let raw = try JSONValue.parse(f.encoded())
        #expect(raw["foo"] == .number(1))
        #expect(raw["mcpServers"]?["tracker"]?["timeout"] == .number(5))
        // secrets stay as placeholders
        #expect(g.servers[1].transport == .stdio(command: "pnpm", args: ["dlx", "tracker-mcp"], env: ["TRACKER_TOKEN": "${TRACKER_TOKEN}"]))
    }

    @Test func mutations() throws {
        var f = try parse(Self.sample)
        f.setAutoApprove("tracker", tool: "x", true)
        f.setAutoApprove("tracker", tool: "x", true)
        #expect(f.servers[1].autoApprove == ["search", "x"])
        f.setAutoApprove("tracker", tool: "x", false)
        #expect(f.servers[1].autoApprove == ["search"])
        f.setToolDisabled("tracker", tool: "t", true)
        f.setToolDisabled("tracker", tool: "manage-webhooks", false)
        #expect(f.servers[1].disabledTools == ["t"])
        var s = f.servers[1]
        s.transport = .stdio(command: "node", args: [], env: [:])
        f.upsert(s)
        #expect(f.servers.count == 2)
        #expect(f.servers[1].transport == .stdio(command: "node", args: [], env: [:]))
        #expect(try JSONValue.parse(f.encoded())["mcpServers"]?["tracker"]?["timeout"] == .number(5))
        f.upsert(MCPServerConfig(name: "neu", transport: .http(url: "http://h", headers: [:])))
        #expect(f.servers.map(\.name) == ["neu", "notizen", "tracker"])
        f.remove("neu")
        #expect(f.servers.count == 2)
    }

    @Test func defaultsNotWritten() throws {
        var f = MCPConfigFile.empty
        f.upsert(MCPServerConfig(name: "a", transport: .stdio(command: "c", args: [], env: [:])))
        let e = try JSONValue.parse(f.encoded())["mcpServers"]?["a"]?.objectValue
        #expect(Set(e?.keys ?? [:].keys) == ["command"])
        f.setDisabled("a", true)
        #expect(try JSONValue.parse(f.encoded())["mcpServers"]?["a"]?["disabled"] == .bool(true))
        f.setDisabled("a", false)
        #expect(try JSONValue.parse(f.encoded())["mcpServers"]?["a"]?["disabled"] == nil)
    }

    @Test func wrongTypesAreEntryErrors() throws {
        let f = try parse(#"""
        {"mcpServers":{
         "a":{"command":"c","disabled":"true"},
         "b":{"command":"c","disabled":1},
         "c":{"command":"c","autoApprove":"search"},
         "d":{"command":"c","disabledTools":["x",1]},
         "e":{"command":"c","env":{"PORT":8080}},
         "f":{"command":"c","args":["x",2]},
         "g":{"url":"http://h","headers":{"A":true}},
         "ok":{"command":"c"}}}
        """#)
        #expect(f.servers.map(\.name) == ["ok"])   // fehlerhafte Server starten nicht
        #expect(Set(f.errors.keys) == ["a", "b", "c", "d", "e", "f", "g"])
    }

    /// Erlaubnisliste `tools` und `prefix` (Standard true; geschrieben wird nur, was vom Standard abweicht).
    @Test func allowListAndPrefix() throws {
        let f = try parse(#"""
        {"mcpServers":{
         "gw":{"command":"c","tools":["a","b"],"prefix":false},
         "plain":{"command":"c"},
         "empty":{"command":"c","tools":[]},
         "bad1":{"command":"c","tools":"a"},
         "bad2":{"command":"c","prefix":"no"}}}
        """#)
        #expect(f.servers.map(\.name) == ["empty", "gw", "plain"])
        #expect(Set(f.errors.keys) == ["bad1", "bad2"])
        let gw = try #require(f.servers.first { $0.name == "gw" })
        #expect(gw.tools == ["a", "b"] && !gw.prefix && gw.allows("a") && !gw.allows("c"))
        let plain = try #require(f.servers.first { $0.name == "plain" })
        #expect(plain.tools == nil && plain.prefix && plain.allows("x"))
        #expect(f.servers.first { $0.name == "empty" }?.allows("a") == false)
        var g = MCPConfigFile.empty
        g.upsert(MCPServerConfig(name: "a", transport: .stdio(command: "c", args: [], env: [:]), disabledTools: ["b"],
                                 tools: ["a", "b"], prefix: false))
        let e = try JSONValue.parse(g.encoded())["mcpServers"]?["a"]
        #expect(e?["tools"] == .array([.string("a"), .string("b")]) && e?["prefix"] == .bool(false))
        #expect(g.servers.first?.allows("b") == false)  // abgeschaltet schlägt Erlaubnisliste
        g.upsert(MCPServerConfig(name: "a", transport: .stdio(command: "c", args: [], env: [:])))
        let plainEntry = try JSONValue.parse(g.encoded())["mcpServers"]?["a"]?.objectValue
        #expect(Set(plainEntry?.keys ?? [:].keys) == ["command"])
    }

    @Test func errorEntriesAreNeverRewritten() throws {
        var f = try parse(#"{"mcpServers":{"w":{"command":"c","env":{"PORT":8080},"autoApprove":["a",1]}}}"#)
        let before = try f.encoded()
        f.setDisabled("w", true)
        f.setAutoApprove("w", tool: "x", true)
        f.setToolDisabled("w", tool: "x", true)
        f.upsert(MCPServerConfig(name: "w", transport: .stdio(command: "n", args: [], env: [:])))
        #expect(try f.encoded() == before)
        #expect(try JSONValue.parse(f.encoded())["mcpServers"]?["w"]?["env"]?["PORT"] == .number(8080))
    }

    @Test func externalTricks() {
        for u in ["http://localhost@evil.com", #"http://evil.com\@127.0.0.1/"#, "http://127.0.0.1@evil.com/x"] {
            #expect(MCPServerConfig(name: "a", transport: .http(url: u, headers: [:])).isExternal, "\(u)")
        }
        #expect(!MCPServerConfig(name: "a", transport: .http(url: "http://127.0.0.1:1/a@b", headers: [:])).isExternal)
    }

    @Test func descriptionRedacts() {
        let s = MCPServerConfig(name: "a", transport: .http(url: "http://h/?k=SECRET", headers: ["Authorization": "SECRET"]))
        let t = MCPServerConfig(name: "b", transport: .stdio(command: "c", args: ["SECRET"], env: ["T": "SECRET"]))
        for x in [String(describing: s), "\(t)", String(reflecting: t.transport)] { #expect(!x.contains("SECRET")) }
    }

    private func tempFile() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-mcp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("mcp.json")
    }
    private func mode(_ url: URL) throws -> Int {
        try #require(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).intValue
    }

    /// Die Datei kann Geheimnisse enthalten: neue Dateien nur für den Nutzer, bestehende Rechte bleiben.
    @Test func saveCreatesPrivateFile() throws {
        let url = try tempFile()
        try MCPConfigFile.empty.save(to: url)
        #expect(try mode(url) == 0o600)
        #expect(try MCPConfigFile.parse(Data(contentsOf: url)) == .empty)
    }

    @Test func saveKeepsExistingPermissionsAndReplacesContent() throws {
        let url = try tempFile()
        try Data(Self.sample.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: url.path)
        var f = try parse(Self.sample)
        f.setAutoApprove("tracker", tool: "x", true)
        try f.save(to: url)
        #expect(try mode(url) == 0o640)
        #expect(try MCPConfigFile.parse(Data(contentsOf: url)) == f)
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == ["mcp.json"])
    }

    /// Eine verlinkte mcp.json (z. B. aus einem Dotfiles-Repo) bleibt ein Link; geschrieben wird ins Ziel, mit dessen Rechten.
    @Test func saveThroughSymlinkKeepsLinkAndTargetMode() throws {
        let target = try tempFile()
        try Data(Self.sample.utf8).write(to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        let link = try tempFile()
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        var f = try parse(Self.sample)
        f.setAutoApprove("tracker", tool: "x", true)
        try f.save(to: link)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == target.path)
        #expect(try mode(target) == 0o600)
        #expect(try MCPConfigFile.parse(Data(contentsOf: target)) == f)
    }
}
