import Foundation
import Testing
@testable import LotseCore

/// Lotse-MCP-Server, Kern (V2 Aufgabe 10): alles in einem Temp-Zuhause, nie `~/.lotse`.
/// Das Zuhause ist eingerichtet wie nach dem ersten App-Start (leeres `state/approved.json`); sonst schreibt der Server nichts.
@Suite final class HomeEditorTests {
    let root: URL
    let home: LotseHome
    let editor: HomeEditor

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-editor-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        home = LotseHome(root: root)
        editor = HomeEditor(home: home)
        ApprovedState.standard(home).load(approveExisting: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    static func toolMD(_ name: String, extra: String = "") -> String {
        "---\nname: \(name)\ndescription: Says hello.\nconfirm: ask\n\(extra)---\nNotes for people.\n"
    }

    static let script = "#!/bin/sh\necho hello\n"

    static func skillMD(_ name: String) -> String { "---\nname: \(name)\ndescription: Writes good tickets.\n---\n# Steps\n" }

    func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    func mode(_ url: URL) -> Int { (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1 }

    /// Alle Dateien unter `state/` mit Inhalt, um „unangetastet“ zu prüfen.
    func stateFingerprint() -> [String: Data] {
        var out: [String: Data] = [:]
        let walk = FileManager.default.enumerator(atPath: home.stateDirectory.path)
        while let item = walk?.nextObject() as? String {
            out[item] = (try? Data(contentsOf: home.stateDirectory.appendingPathComponent(item))) ?? Data()
        }
        return out
    }

    /// Ein bestätigtes Tool `alt`, damit `state/` existiert.
    func approvedBaseline() throws {
        try editor.writeTool("alt", toolMD: Self.toolMD("alt"), script: Self.script)
        try "Sei knapp.".write(to: home.instructionsFile, atomically: true, encoding: .utf8)
        try #"{"mcpServers":{"bestand":{"command":"echo","autoApprove":["x"]}},"andere":{"bleibt":true}}"#
            .write(to: home.mcpFile, atomically: true, encoding: .utf8)
        ApprovedState.standard(home).load(approveExisting: true)
    }

    func expectFailure(_ contains: String? = nil, _ body: () throws(HomeEditor.Failure) -> Void) {
        do {
            try body()
            Issue.record("expected a failure")
        } catch {
            if let contains { #expect(error.message.contains(contains), "\(error.message)") }
        }
    }

    // MARK: Tools

    @Test func writeToolCreatesExecutableScriptAndWaits() throws {
        let before = stateFingerprint()
        let w = try editor.writeTool("hallo", toolMD: Self.toolMD("hallo"), script: Self.script,
                                     files: ["references/notes.md": "x"])
        let dir = home.toolsDirectory.appendingPathComponent("hallo")
        #expect(w.state == .waiting)
        #expect(text(dir.appendingPathComponent("run.sh")) == Self.script)
        #expect(mode(dir.appendingPathComponent("run.sh")) == 0o700)
        #expect(mode(dir.appendingPathComponent("TOOL.md")) == 0o600)
        #expect(mode(dir.appendingPathComponent("references/notes.md")) == 0o600)
        #expect(ToolCatalog(root: home.toolsDirectory).entry(folder: "hallo")?.isValid == true)
        // Kein versteckter Rest neben dem Ordner, state/ unverändert.
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.toolsDirectory.path) == ["hallo"])
        #expect(stateFingerprint() == before)
        #expect(HomeTools.writtenText(w, kind: "Tool", name: "hallo").hasPrefix("Written. Waiting for confirmation in Lotse.\nTool: hallo"))
    }

    /// App-Seite: was der Server schreibt, erscheint im bestätigten Stand als wartende Änderung, ohne dass sich state/ ändert.
    @Test func writtenToolIsPendingInApp() throws {
        try approvedBaseline()
        let before = stateFingerprint()
        try editor.writeTool("neu", toolMD: Self.toolMD("neu"), script: Self.script)
        try editor.writeTool("alt", toolMD: Self.toolMD("alt"), script: "#!/bin/sh\necho anders\n")
        let app = ApprovedState.standard(home)
        #expect(app.load(approveExisting: false) == .loaded)
        let pending = app.pending().filter { $0.kind == .tool }
        #expect(pending.map(\.key) == ["alt", "neu"])
        #expect(pending.first { $0.key == "neu" }?.isNew == true)
        #expect(app.isEffective(.tool, "alt") == false && app.isEffective(.tool, "neu") == false)
        #expect(stateFingerprint() == before)
    }

    @Test func replacingRemovesOldFilesAndUsesRunName() throws {
        try editor.writeTool("hallo", toolMD: Self.toolMD("hallo"), script: Self.script, files: ["alt.txt": "weg"])
        try editor.writeTool("hallo", toolMD: Self.toolMD("hallo", extra: "run: bin/start.py\n"), script: "#!/usr/bin/env python3\nprint(1)\n")
        let dir = home.toolsDirectory.appendingPathComponent("hallo")
        #expect(!exists(dir.appendingPathComponent("alt.txt")) && !exists(dir.appendingPathComponent("run.sh")))
        #expect(mode(dir.appendingPathComponent("bin/start.py")) == 0o700)
        #expect(ToolCatalog(root: home.toolsDirectory).entry(folder: "hallo")?.isValid == true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.toolsDirectory.path) == ["hallo"])
    }

    @Test func invalidToolMDWritesNothing() {
        expectFailure("TOOL.md is not valid") { () throws(HomeEditor.Failure) in
            try editor.writeTool("hallo", toolMD: Self.toolMD("hallo", extra: "confirmm: ask\n"), script: Self.script)
        }
        expectFailure("TOOL.md is not valid") { () throws(HomeEditor.Failure) in
            try editor.writeTool("hallo", toolMD: Self.toolMD("anders"), script: Self.script)
        }
        expectFailure("TOOL.md is not valid") { () throws(HomeEditor.Failure) in
            try editor.writeTool("hallo", toolMD: "kein Kopf", script: Self.script)
        }
        expectFailure("TOOL.md is not valid") { () throws(HomeEditor.Failure) in
            try editor.writeTool("hallo", toolMD: Self.toolMD("hallo", extra: "run: ../../evil.sh\n"), script: Self.script)
        }
        expectFailure("#!") { () throws(HomeEditor.Failure) in
            try editor.writeTool("hallo", toolMD: Self.toolMD("hallo"), script: "echo ohne shebang")
        }
        #expect(!exists(home.toolsDirectory.appendingPathComponent("hallo")))
    }

    @Test(arguments: ["", "Hallo", "a/b", "../x", "..", ".x", "-a", "a--b", "a b", String(repeating: "a", count: 65)])
    func invalidNamesAreRejected(_ name: String) {
        expectFailure("Invalid name") { () throws(HomeEditor.Failure) in
            try editor.writeTool(name, toolMD: Self.toolMD(name), script: Self.script)
        }
        expectFailure("Invalid name") { () throws(HomeEditor.Failure) in try editor.writeSkill(name, skillMD: Self.skillMD(name)) }
        #expect((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] == ["state"])
    }

    @Test(arguments: ["../x", "/etc/x", "a/../b", "./a", ".hidden", "a/.git/config", "~/x", "a\\b", "a//b", "a/b/c/d/e", "x\ny",
                      "a\tb.md", "notes\u{202E}dm.sh", "a\u{200B}b.md", "a\u{7F}b"])
    func pathAttacksInFilesAreRejected(_ path: String) {
        expectFailure("is not allowed") { () throws(HomeEditor.Failure) in
            try editor.writeTool("hallo", toolMD: Self.toolMD("hallo"), script: Self.script, files: [path: "x"])
        }
        expectFailure("is not allowed") { () throws(HomeEditor.Failure) in
            try editor.writeSkill("hallo", skillMD: Self.skillMD("hallo"), files: [path: "x"])
        }
        #expect(!exists(home.toolsDirectory) && !exists(home.skillsDirectory))
    }

    @Test func collisionsAndSizesAreRejected() {
        expectFailure("given separately") { () throws(HomeEditor.Failure) in
            try editor.writeTool("hallo", toolMD: Self.toolMD("hallo"), script: Self.script, files: ["RUN.sh": "x"])
        }
        expectFailure("given separately") { () throws(HomeEditor.Failure) in
            try editor.writeSkill("hallo", skillMD: Self.skillMD("hallo"), files: ["skill.md": "x"])
        }
        expectFailure("same name") { () throws(HomeEditor.Failure) in
            try editor.writeSkill("hallo", skillMD: Self.skillMD("hallo"), files: ["a.md": "x", "A.md": "y"])
        }
        expectFailure("both as a file and as a folder") { () throws(HomeEditor.Failure) in
            try editor.writeSkill("hallo", skillMD: Self.skillMD("hallo"), files: ["a": "x", "a/b.md": "y"])
        }
        let big = String(repeating: "x", count: HomeEditor.maxFileBytes + 1)
        expectFailure("too large") { () throws(HomeEditor.Failure) in
            try editor.writeTool("hallo", toolMD: Self.toolMD("hallo"), script: "#!/bin/sh\n" + big)
        }
        expectFailure("too large") { () throws(HomeEditor.Failure) in
            try editor.writeSkill("hallo", skillMD: Self.skillMD("hallo"), files: ["a.md": big])
        }
        let many = Dictionary(uniqueKeysWithValues: (0...HomeEditor.maxExtraFiles).map { ("f\($0).md", "x") })
        expectFailure("too many") { () throws(HomeEditor.Failure) in
            try editor.writeSkill("hallo", skillMD: Self.skillMD("hallo"), files: many)
        }
        let chunk = String(repeating: "x", count: HomeEditor.maxFileBytes)
        let total = Dictionary(uniqueKeysWithValues: (0..<5).map { ("f\($0).md", chunk) })
        expectFailure("All files together") { () throws(HomeEditor.Failure) in
            try editor.writeSkill("hallo", skillMD: Self.skillMD("hallo"), files: total)
        }
        expectFailure("NUL") { () throws(HomeEditor.Failure) in
            try editor.writeSkill("hallo", skillMD: Self.skillMD("hallo"), files: ["a.md": "a\0b"])
        }
        #expect(!exists(home.toolsDirectory.appendingPathComponent("hallo")) && !exists(home.skillsDirectory.appendingPathComponent("hallo")))
    }

    @Test func symlinkTargetsAreNeverWritten() throws {
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-outside-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try "fremd".write(to: outside.appendingPathComponent("TOOL.md"), atomically: true, encoding: .utf8)
        // Tool-Ordner ist eine Verknüpfung nach draußen.
        try FileManager.default.createDirectory(at: home.toolsDirectory, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.toolsDirectory.appendingPathComponent("link"), withDestinationURL: outside)
        expectFailure("symbolic link") { () throws(HomeEditor.Failure) in
            try editor.writeTool("link", toolMD: Self.toolMD("link"), script: Self.script)
        }
        #expect(text(outside.appendingPathComponent("TOOL.md")) == "fremd")
        // Lesen auch nicht: die Verknüpfung könnte auf LotseHome selbst zeigen (Gedächtnis, settings.json).
        expectFailure("symbolic link") { () throws(HomeEditor.Failure) in _ = try editor.readTool("link") }
        try FileManager.default.createDirectory(at: home.skillsDirectory, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.skillsDirectory.appendingPathComponent("home"), withDestinationURL: root)
        expectFailure("symbolic link") { () throws(HomeEditor.Failure) in _ = try editor.readSkill("home") }
        try FileManager.default.removeItem(at: home.skillsDirectory)
        // Löschen nimmt nur die Verknüpfung weg.
        try editor.deleteTool("link")
        #expect(!exists(home.toolsDirectory.appendingPathComponent("link")))
        #expect(text(outside.appendingPathComponent("TOOL.md")) == "fremd")
        // skills/ selbst ist eine Verknüpfung nach draußen.
        try FileManager.default.createSymbolicLink(at: home.skillsDirectory, withDestinationURL: outside)
        expectFailure("symbolic link") { () throws(HomeEditor.Failure) in try editor.writeSkill("neu", skillMD: Self.skillMD("neu")) }
        #expect(!exists(outside.appendingPathComponent("neu")))
        // mcp.json und instructions.md als Verknüpfung: nicht angefasst.
        let target = outside.appendingPathComponent("mcp.json")
        try #"{"mcpServers":{}}"#.write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: home.mcpFile, withDestinationURL: target)
        expectFailure("symbolic link") { () throws(HomeEditor.Failure) in
            try editor.writeMCPServer("x", .init(command: "echo"))
        }
        #expect(text(target) == #"{"mcpServers":{}}"#)
        try FileManager.default.createSymbolicLink(at: home.instructionsFile, withDestinationURL: outside.appendingPathComponent("TOOL.md"))
        expectFailure("symbolic link") { () throws(HomeEditor.Failure) in try editor.writeInstructions("neu") }
        #expect(text(outside.appendingPathComponent("TOOL.md")) == "fremd")
    }

    @Test func deleteTakesEffectImmediately() throws {
        try approvedBaseline()
        try editor.deleteTool("alt")
        #expect(!exists(home.toolsDirectory.appendingPathComponent("alt")))
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.toolsDirectory.path) == [])
        let app = ApprovedState.standard(home)
        app.load(approveExisting: false)
        #expect(app.status(.tool, "alt") == .deleted && app.effective(.tool, "alt") == nil)
        expectFailure("does not exist") { () throws(HomeEditor.Failure) in try editor.deleteTool("alt") }
        expectFailure("does not exist") { () throws(HomeEditor.Failure) in try editor.deleteSkill("gibt-es-nicht") }
        expectFailure("does not exist") { () throws(HomeEditor.Failure) in try editor.deleteTool("../state") }
    }

    /// Vor dem ersten App-Start (kein approved.json), während eines Umzugs (`.migrating`) oder solange am alten Ort noch etwas
    /// umziehen müsste, schreibt der Server nichts: der erste Start übernähme es sonst als bestätigt.
    @Test func notSetUpRefusesWrites() throws {
        func refuses(_ e: HomeEditor) {
            expectFailure("Start Lotse once first") { () throws(HomeEditor.Failure) in
                try e.writeTool("hallo", toolMD: Self.toolMD("hallo"), script: Self.script)
            }
            expectFailure("Start Lotse once first") { () throws(HomeEditor.Failure) in try e.writeSkill("s", skillMD: Self.skillMD("s")) }
            expectFailure("Start Lotse once first") { () throws(HomeEditor.Failure) in try e.writeMCPServer("m", .init(command: "echo")) }
            expectFailure("Start Lotse once first") { () throws(HomeEditor.Failure) in try e.writeInstructions("x") }
        }
        try FileManager.default.removeItem(at: home.approvedFile)
        refuses(editor)
        ApprovedState.standard(home).load(approveExisting: true)
        try "".write(to: root.appendingPathComponent(HomeMigration.markerName), atomically: true, encoding: .utf8)
        refuses(editor)
        try FileManager.default.removeItem(at: root.appendingPathComponent(HomeMigration.markerName))
        let legacy = root.appendingPathComponent("legacy", isDirectory: true)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try "{}".write(to: legacy.appendingPathComponent("mcp.json"), atomically: true, encoding: .utf8)
        refuses(HomeEditor(home: home, legacy: legacy))
        #expect(!exists(home.toolsDirectory) && !exists(home.skillsDirectory) && !exists(home.mcpFile) && !exists(home.instructionsFile))
        try "moved".write(to: legacy.appendingPathComponent(HomeMigration.movedName), atomically: true, encoding: .utf8)
        #expect(try HomeEditor(home: home, legacy: legacy).writeTool("hallo", toolMD: Self.toolMD("hallo"), script: Self.script).state == .waiting)
    }

    @Test func missingHomeIsNotCreated() throws {
        let missing = HomeEditor(home: LotseHome(root: root.appendingPathComponent("fehlt")))
        expectFailure("does not exist yet") { () throws(HomeEditor.Failure) in
            try missing.writeTool("hallo", toolMD: Self.toolMD("hallo"), script: Self.script)
        }
        expectFailure("does not exist yet") { () throws(HomeEditor.Failure) in try missing.writeInstructions("x") }
        expectFailure("does not exist yet") { () throws(HomeEditor.Failure) in try missing.writeMCPServer("x", .init(command: "echo")) }
        #expect(!exists(root.appendingPathComponent("fehlt")))
        #expect(missing.listTools().isEmpty && missing.status().nothingConfirmed)
    }

    @Test func readToolShowsFilesAndState() throws {
        try editor.writeTool("hallo", toolMD: Self.toolMD("hallo"), script: Self.script, files: ["a.md": "A"])
        let json = try editor.readTool("hallo")
        #expect(json["state"]?.stringValue == "waiting")
        let files = json["files"]?.arrayValue ?? []
        #expect(files.compactMap { $0["path"]?.stringValue } == ["TOOL.md", "a.md", "run.sh"])
        #expect(files.last?["executable"]?.boolValue == true && files.last?["content"]?.stringValue == Self.script)
        expectFailure("does not exist") { () throws(HomeEditor.Failure) in _ = try editor.readTool("fehlt") }
    }

    // MARK: Skills

    @Test func writeSkillValidatesAndWaits() throws {
        let w = try editor.writeSkill("tickets", skillMD: Self.skillMD("tickets"), files: ["scripts/x.sh": "#!/bin/sh\n"])
        #expect(w.state == .waiting)
        let dir = home.skillsDirectory.appendingPathComponent("tickets")
        #expect(mode(dir.appendingPathComponent("scripts/x.sh")) == 0o600) // Skills führen nichts aus
        #expect(SkillCatalog(root: home.skillsDirectory).entry(folder: "tickets")?.isValid == true)
        expectFailure("SKILL.md is not valid") { () throws(HomeEditor.Failure) in
            try editor.writeSkill("leer", skillMD: "---\nname: leer\n---\n")
        }
        expectFailure("SKILL.md is not valid") { () throws(HomeEditor.Failure) in
            try editor.writeSkill("lang", skillMD: "---\nname: lang\ndescription: \(String(repeating: "x", count: 1025))\n---\n")
        }
        #expect(!exists(home.skillsDirectory.appendingPathComponent("leer")) && !exists(home.skillsDirectory.appendingPathComponent("lang")))
        #expect(editor.listSkills().map(\.name) == ["tickets"])
        try editor.deleteSkill("tickets")
        #expect(editor.listSkills().isEmpty)
    }

    // MARK: MCP

    @Test func writeMCPServerChangesOnlyItsEntry() throws {
        try approvedBaseline()
        let before = try JSONValue.parse(Data(contentsOf: home.mcpFile))
        let w = try editor.writeMCPServer("github", .init(command: "npx", args: ["-y", "@modelcontextprotocol/server-github"],
                                                          env: ["GITHUB_TOKEN": "${GITHUB_TOKEN}"]))
        #expect(w.state == .waiting && w.warnings.isEmpty)
        let after = try JSONValue.parse(Data(contentsOf: home.mcpFile))
        #expect(after["andere"] == before["andere"])
        #expect(after["mcpServers"]?["bestand"] == before["mcpServers"]?["bestand"])
        #expect(after["mcpServers"]?["github"]?["env"]?["GITHUB_TOKEN"]?.stringValue == "${GITHUB_TOKEN}")
        #expect(mode(home.mcpFile) == 0o600 || mode(home.mcpFile) == 0o644)
        let app = ApprovedState.standard(home)
        app.load(approveExisting: false)
        #expect(app.pending().map(\.id) == ["mcpServer/github"])

        // Bestehenden Eintrag ändern: Schalter und autoApprove bleiben, Verbindung wird ersetzt.
        try editor.writeMCPServer("bestand", .init(command: "echo", args: ["neu"]))
        let entry = try JSONValue.parse(Data(contentsOf: home.mcpFile))["mcpServers"]?["bestand"]
        #expect(entry?["autoApprove"] == .array([.string("x")]) && entry?["args"] == .array([.string("neu")]))
        app.load(approveExisting: false)
        #expect(app.status(.mcpServer, "bestand") == .changed)
        #expect(try MCPConfigFile.parse(Data(contentsOf: home.mcpFile)).effective(app).servers.first { $0.name == "bestand" }?.transport
            == .stdio(command: "echo", args: [], env: [:])) // bis zur Bestätigung gilt die bestätigte Fassung
    }

    @Test func switchingOffIsActiveAtOnce() throws {
        try approvedBaseline()
        let w = try editor.writeMCPServer("bestand", .init(command: "echo", disabled: true))
        #expect(w.state == .active)
        try editor.deleteMCPServer("bestand")
        let file = try JSONValue.parse(Data(contentsOf: home.mcpFile))
        #expect(file["mcpServers"]?.objectValue?.isEmpty == true && file["andere"] != nil)
        expectFailure("There is no MCP server") { () throws(HomeEditor.Failure) in try editor.deleteMCPServer("bestand") }
    }

    @Test func mcpEntryShapeIsChecked() throws {
        expectFailure("not both") { () throws(HomeEditor.Failure) in try editor.writeMCPServer("x", .init(command: "a", url: "https://x.example")) }
        expectFailure("Give command") { () throws(HomeEditor.Failure) in try editor.writeMCPServer("x", .init()) }
        expectFailure("http or https") { () throws(HomeEditor.Failure) in try editor.writeMCPServer("x", .init(url: "file:///etc/passwd")) }
        expectFailure("Invalid server name") { () throws(HomeEditor.Failure) in try editor.writeMCPServer("a b", .init(command: "echo")) }
        expectFailure("Invalid server name") { () throws(HomeEditor.Failure) in try editor.writeMCPServer("_x", .init(command: "echo")) }
        expectFailure("only apply to url") { () throws(HomeEditor.Failure) in
            try editor.writeMCPServer("x", .init(command: "echo", headers: ["A": "b"]))
        }
        #expect(!exists(home.mcpFile))
        // Kaputte mcp.json bleibt, wie sie ist.
        try "{ kaputt".write(to: home.mcpFile, atomically: true, encoding: .utf8)
        expectFailure("not valid JSON") { () throws(HomeEditor.Failure) in try editor.writeMCPServer("x", .init(command: "echo")) }
        #expect(text(home.mcpFile) == "{ kaputt")
    }

    @Test(arguments: [
        HomeEditor.ServerSpec(command: "npx", env: ["GITHUB_TOKEN": "abc123def456"]),
        HomeEditor.ServerSpec(command: "npx", env: ["API_KEY": "hunter22"]),
        HomeEditor.ServerSpec(command: "npx", args: ["--token", "s3cr3t-value"]),
        HomeEditor.ServerSpec(command: "npx", args: ["--api-key=s3cr3t"]),
        HomeEditor.ServerSpec(command: "npx", args: ["ghp_abcdefghijklmnopqrstuvwxyz0123456789"]),
        HomeEditor.ServerSpec(command: "npx", env: ["X": "sk-abcdefghijklmnopqrstuvwxyz"]),
        HomeEditor.ServerSpec(url: "https://mcp.example/mcp", headers: ["Authorization": "Bearer abcdef"]),
        HomeEditor.ServerSpec(url: "https://mcp.example/mcp", headers: ["X-Api-Key": "abcdef"]),
        HomeEditor.ServerSpec(url: "https://mcp.example/mcp?api_key=abcdef"),
        HomeEditor.ServerSpec(url: "https://user:pass@mcp.example/mcp"),
    ])
    func plainSecretsAreRejected(_ spec: HomeEditor.ServerSpec) {
        expectFailure("secret") { () throws(HomeEditor.Failure) in try editor.writeMCPServer("x", spec) }
        expectFailure("${") { () throws(HomeEditor.Failure) in try editor.writeMCPServer("x", spec) }
        #expect(!exists(home.mcpFile))
    }

    @Test(arguments: [
        HomeEditor.ServerSpec(command: "npx", env: ["GITHUB_TOKEN": "${GITHUB_TOKEN}"]),
        HomeEditor.ServerSpec(command: "npx", args: ["--token", "${TOKEN}"]),
        HomeEditor.ServerSpec(command: "npx", env: ["GOOGLE_APPLICATION_CREDENTIALS": "/Users/x/creds.json", "AUTH_ENABLED": "true"]),
        HomeEditor.ServerSpec(command: "npx", args: ["-y", "@modelcontextprotocol/server-filesystem", "/Users/x/Documents"]),
        HomeEditor.ServerSpec(url: "https://mcp.example/mcp", headers: ["Authorization": "Bearer ${API_TOKEN}"]),
        HomeEditor.ServerSpec(url: "https://mcp.example/mcp?api_key=${KEY}&lang=de"),
    ])
    func referencesAreAccepted(_ spec: HomeEditor.ServerSpec) throws {
        let w = try editor.writeMCPServer("x", spec)
        #expect(w.warnings.isEmpty, "\(w.warnings)")
    }

    @Test func serverNamesDifferingOnlyInCaseAreRejected() throws {
        try editor.writeMCPServer("github", .init(command: "echo"))
        expectFailure("upper/lower case") { () throws(HomeEditor.Failure) in try editor.writeMCPServer("GitHub", .init(command: "echo")) }
        try editor.writeMCPServer("github", .init(command: "echo", args: ["neu"])) // derselbe Name bleibt änderbar
        #expect(try editor.listMCPServers().map(\.item.name) == ["github"])
    }

    @Test(arguments: [
        HomeEditor.ServerSpec(command: "npx", env: ["PASSWORD": "${X}hunter2"]),
        HomeEditor.ServerSpec(command: "npx", env: ["DB_PASS": "hunter2 ${X}"]),
        HomeEditor.ServerSpec(url: "https://${USER}:hunter2@h.example/mcp"),
        HomeEditor.ServerSpec(url: "https://h.example/mcp", headers: ["Authorization": "Bearer ${X}abc"]),
        HomeEditor.ServerSpec(command: "npx", env: ["accessToken": "abc"]),
        // Re-Review: Ziffern und Zusätze am Namen, Adressen an Geheimnis-Orten, Anmeldedaten in Adressen unter Ort-Namen.
        HomeEditor.ServerSpec(command: "npx", env: ["GITHUB_TOKEN2": "hunter2"]),
        HomeEditor.ServerSpec(command: "npx", env: ["PASSWORD1": "hunter2"]),
        HomeEditor.ServerSpec(command: "npx", env: ["APIKEY2": "hunter2"]),
        HomeEditor.ServerSpec(command: "npx", env: ["API_KEY_PROD": "hunter2"]),
        HomeEditor.ServerSpec(command: "npx", env: ["PASSWORD": "https://hunter2"]),
        HomeEditor.ServerSpec(command: "npx", env: ["API_KEY": "http://sk123abc"]),
        HomeEditor.ServerSpec(command: "npx", args: ["--token", "https://hunter2"]),
        HomeEditor.ServerSpec(command: "npx", env: ["OAUTH_TOKEN_URL": "https://login.example/token?client_secret=hunter2"]),
        HomeEditor.ServerSpec(command: "npx", args: ["--auth-url", "https://user:hunter2@auth.example/x"]),
    ])
    func referencesMixedWithLiteralSecretsAreRejected(_ spec: HomeEditor.ServerSpec) {
        expectFailure("secret") { () throws(HomeEditor.Failure) in try editor.writeMCPServer("x", spec) }
        #expect(!exists(home.mcpFile))
    }

    @Test(arguments: [
        HomeEditor.ServerSpec(command: "git-mcp", env: ["GIT_AUTHOR_NAME": "Sam", "SESSION_TIMEOUT": "30"]),
        HomeEditor.ServerSpec(command: "npx", env: ["OAUTH_AUTHORIZE_URL": "https://login.example/authorize", "MONKEY": "banana"]),
        HomeEditor.ServerSpec(command: "npx", env: ["OAUTH_TOKEN_URL": "https://login.example/token"]),
        HomeEditor.ServerSpec(command: "npx", args: ["--auth-url", "https://auth.example/x"]),
        HomeEditor.ServerSpec(url: "https://h.example/mcp", headers: ["Authorization": "token ${GH}"]),
        HomeEditor.ServerSpec(url: "https://${USER}:${PASS}@h.example/mcp"),
        HomeEditor.ServerSpec(command: "npx", env: ["PASSWORD": "${DB_PASSWORD}", "GITHUB_TOKEN2": "${GH2}", "TOKEN_FILE": "~/.token"]),
    ])
    func harmlessNamesAndValuesAreAccepted(_ spec: HomeEditor.ServerSpec) throws {
        let w = try editor.writeMCPServer("x", spec)
        #expect(w.warnings.isEmpty, "\(w.warnings)")
    }

    @Test func sensitiveNames() {
        for name in ["GITHUB_TOKEN", "GITHUB_TOKEN2", "PASSWORD1", "APIKEY2", "API_KEY_PROD", "apiKey2", "DB_PASS", "x-api-key"] {
            #expect(SecretCheck.isSensitiveName(name), "\(name)")
        }
        for name in ["GIT_AUTHOR_NAME", "SESSION_TIMEOUT", "OAUTH_TOKEN_URL", "auth-url", "TOKEN_FILE", "PORT2", "MONKEY"] {
            #expect(!SecretCheck.isSensitiveName(name), "\(name)")
        }
    }

    @Test func randomLookingValuesOnlyWarn() throws {
        let w = try editor.writeMCPServer("x", .init(command: "npx", args: ["--project", "Q3xk9LmZ2pV7rT8wY1aB4cD"]))
        #expect(w.state == .waiting && w.warnings.count == 1)
        #expect(HomeTools.writtenText(w, kind: "MCP server", name: "x").contains("Warning:"))
    }

    @Test func listMCPServersHidesSecrets() throws {
        try #"""
        {"mcpServers":{"a":{"command":"npx","args":["--token","klartext-geheim"],"env":{"GITHUB_TOKEN":"ghp_abcdefghijklmnopqrstuvwxyz0123","MODE":"fast","REF":"${GITHUB_TOKEN}"}},
         "b":{"url":"https://h.example/mcp?token=abcdef","headers":{"Authorization":"Bearer abcdef"}}}}
        """#.write(to: home.mcpFile, atomically: true, encoding: .utf8)
        let list = try editor.listMCPServers()
        let a = try #require(list.first { $0.item.name == "a" }?.entry)
        #expect(a["args"] == .array([.string("--token"), .string("<hidden>")]))
        #expect(a["env"]?["GITHUB_TOKEN"]?.stringValue == "<hidden>" && a["env"]?["MODE"]?.stringValue == "fast")
        #expect(a["env"]?["REF"]?.stringValue == "${GITHUB_TOKEN}")
        let b = try #require(list.first { $0.item.name == "b" }?.entry)
        #expect(b["headers"]?["Authorization"]?.stringValue == "<hidden>")
        #expect(b["url"]?.stringValue?.contains("abcdef") == false)
        let rendered = HomeTools(home: home).call("list_mcp_servers", arguments: nil).text
        #expect(!rendered.contains("ghp_") && !rendered.contains("klartext-geheim") && !rendered.contains("abcdef"))
    }

    // MARK: Anweisungen, Status

    @Test func instructionsAreCheckedAndWait() throws {
        try approvedBaseline()
        expectFailure("too long") { () throws(HomeEditor.Failure) in
            try editor.writeInstructions(String(repeating: "x", count: InstructionsSource.maxCharacters + 1))
        }
        #expect(text(home.instructionsFile) == "Sei knapp.")
        #expect(try editor.writeInstructions("Antworte kurz.").state == .waiting)
        let r = editor.readInstructions()
        #expect(r.text == "Antworte kurz." && r.state == .waiting)
        let app = ApprovedState.standard(home)
        app.load(approveExisting: false)
        #expect(app.instructions == "Sei knapp.")
    }

    @Test func statusSortsByState() throws {
        try approvedBaseline()
        try editor.writeTool("neu", toolMD: Self.toolMD("neu"), script: Self.script)
        let broken = home.toolsDirectory.appendingPathComponent("kaputt")
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try "kein Kopf".write(to: broken.appendingPathComponent("TOOL.md"), atomically: true, encoding: .utf8)
        let s = editor.status()
        #expect(s.tools.filter { $0.state == .active }.map(\.name) == ["alt"])
        #expect(s.tools.filter { $0.state == .waiting }.map(\.name) == ["neu"])
        #expect(s.tools.filter { $0.state == .invalid }.map(\.name) == ["kaputt"])
        #expect(s.mcpServers.map(\.state) == [.active] && s.instructions.state == .active && !s.nothingConfirmed)
        let json = try JSONValue.parse(Data(HomeTools(home: home).call("status", arguments: nil).text.utf8))
        #expect(json["tools"]?["waiting"] == .array([.string("neu")]))
        #expect(json["tools"]?["invalid"]?.arrayValue?.first?["problem"]?.stringValue?.isEmpty == false)
    }

    /// Alle Schreibwerkzeuge nacheinander: state/ bleibt Byte für Byte, wie es war.
    @Test func stateIsNeverTouched() throws {
        try approvedBaseline()
        let before = stateFingerprint()
        let tools = HomeTools(home: home)
        func call(_ name: String, _ args: [String: JSONValue]) { _ = tools.call(name, arguments: .object(args)) }
        call("write_tool", ["name": .string("neu"), "tool_md": .string(Self.toolMD("neu")), "script": .string(Self.script)])
        call("write_skill", ["name": .string("s"), "skill_md": .string(Self.skillMD("s"))])
        call("write_mcp_server", ["name": .string("m"), "command": .string("echo")])
        call("write_instructions", ["text": .string("neu")])
        for read in ["list_tools", "list_skills", "list_mcp_servers", "read_instructions", "status"] { call(read, [:]) }
        call("delete_tool", ["name": .string("alt")])
        call("delete_skill", ["name": .string("s")])
        call("delete_mcp_server", ["name": .string("bestand")])
        #expect(stateFingerprint() == before)
    }
}

@Suite struct HomeToolsTests {
    @Test func definitionsMatchTheBrief() {
        let names = HomeTools.definitions.map(\.name)
        #expect(names == ["list_tools", "read_tool", "write_tool", "delete_tool", "list_skills", "read_skill", "write_skill",
                          "delete_skill", "list_mcp_servers", "write_mcp_server", "delete_mcp_server", "read_instructions",
                          "write_instructions", "status", "list_packs", "install_pack", "uninstall_pack"])
        for d in HomeTools.definitions {
            let reads = d.name.hasPrefix("list_") || d.name.hasPrefix("read_") || d.name == "status"
            #expect(d.readOnly == reads, "\(d.name)")
            #expect(d.destructive == !reads, "\(d.name)")
            #expect(d.inputSchema["additionalProperties"] == .bool(false))
            #expect(!d.description.isEmpty)
        }
    }

    @Test func argumentsAreStrict() throws {
        let def = try #require(HomeTools.definitions.first { $0.name == "write_tool" })
        #expect(throws: HomeEditor.Failure.self) { try HomeTools.validate(.object(["name": .string("a")]), def) }
        #expect(throws: HomeEditor.Failure.self) {
            try HomeTools.validate(.object(["name": .string("a"), "tool_md": .string("x"), "script": .string("y"), "extra": .bool(true)]), def)
        }
        #expect(throws: HomeEditor.Failure.self) {
            try HomeTools.validate(.object(["name": .number(1), "tool_md": .string("x"), "script": .string("y")]), def)
        }
        #expect(throws: HomeEditor.Failure.self) {
            try HomeTools.validate(.object(["name": .string("a"), "tool_md": .string("x"), "script": .string("y"), "files": .object(["a": .number(1)])]), def)
        }
        #expect(throws: HomeEditor.Failure.self) { try HomeTools.validate(.array([]), def) }
        let ok = try HomeTools.validate(.object(["name": .string("a"), "tool_md": .string("x"), "script": .string("y")]), def)
        #expect(ok.count == 3)
        let status = try #require(HomeTools.definitions.first { $0.name == "status" })
        #expect(try HomeTools.validate(nil, status).isEmpty)
        let r = HomeTools(home: LotseHome(root: URL(fileURLWithPath: "/nonexistent-lotse"))).call("gibt_es_nicht", arguments: nil)
        #expect(r.isError)
    }
}

@Suite struct MCPConfigLockTests {
    /// Zwei Schreiber (hier zwei Deskriptoren, wie App und Server) kommen nicht gleichzeitig in den Bereich.
    @Test func secondHolderWaits() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-lock-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("mcp.json")
        // Erst messen, wenn der andere die Sperre sicher hat (unter Last kam der Task sonst zu spät und es gab nichts zu warten).
        let held = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            MCPConfigLock.withLock(file) { held.signal(); usleep(300_000) }
            done.signal()
        }
        held.wait()
        let start = ContinuousClock.now
        MCPConfigLock.withLock(file) {}
        #expect(ContinuousClock.now - start > .milliseconds(150))
        done.wait()
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(MCPConfigLock.fileName).path))
    }
}
