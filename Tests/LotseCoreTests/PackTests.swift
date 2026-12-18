import Foundation
import Testing
@testable import LotseCore

/// Ein Git-Repo im Temp-Ordner als Paketquelle (`file://`), nie das Netz. git ohne Nutzer- und System-Konfiguration.
struct TestRepo {
    let dir: URL

    init(in parent: URL, name: String = "lotse-demo") throws {
        dir = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Self.git(["init", "-q", "-b", "main", "."], in: dir)
    }

    var url: String { URL(fileURLWithPath: dir.path, isDirectory: true).absoluteString }

    @discardableResult
    static func git(_ args: [String], in dir: URL) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-c", "user.name=Lotse Test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false"] + args
        p.currentDirectoryURL = dir
        p.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "HOME": dir.path]
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw NSError(domain: "git", code: Int(p.terminationStatus), userInfo: [NSLocalizedDescriptionKey: String(decoding: errData, as: UTF8.self)])
        }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func write(_ path: String, _ text: String, executable: Bool = false) throws {
        let url = dir.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        chmod(url.path, executable ? 0o755 : 0o644)
    }

    func link(_ path: String, to destination: String) throws {
        let url = dir.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: destination)
    }

    @discardableResult
    func commit(_ message: String = "change") throws -> String {
        try Self.git(["add", "-A"], in: dir)
        try Self.git(["commit", "-q", "-m", message], in: dir)
        return try Self.git(["rev-parse", "HEAD"], in: dir)
    }

    static func toolMD(_ name: String, description: String = "Rolls a die.") -> String {
        "---\nname: \(name)\ndescription: \(description)\nconfirm: ask\n---\nNotes.\n"
    }

    static func skillMD(_ name: String, description: String = "Writes good tickets.") -> String {
        "---\nname: \(name)\ndescription: \(description)\n---\n# Steps\n"
    }

    /// Ein Paket mit Tool `wuerfeln`, Skill `ticket` und MCP-Server `demo`.
    func standardPack(name: String = "demo", script: String = "#!/bin/sh\necho 4\n") throws {
        try write("lotse-pack.json", """
            {"name": "\(name)", "description": "Demo pack.", "version": "1.0.0", "minLotse": "0.1.0",
             "contents": ["tools/wuerfeln", "skills/ticket", "mcp/demo.json"]}
            """)
        try write("tools/wuerfeln/TOOL.md", Self.toolMD("wuerfeln"))
        try write("tools/wuerfeln/run.sh", script, executable: true)
        try write("skills/ticket/SKILL.md", Self.skillMD("ticket"))
        try write("skills/ticket/references/guide.md", "Be brief.\n")
        try write("mcp/demo.json", #"{"command": "demo-mcp", "args": ["--stdio"], "env": {"DEMO_TOKEN": "${DEMO_TOKEN}"}}"#)
        try write("README.md", "Demo\n")
    }
}

@Suite final class PackManagerTests {
    let root: URL
    let home: LotseHome
    let manager: PackManager
    let repos: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-packs-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        home = LotseHome(root: root.appendingPathComponent("home", isDirectory: true))
        repos = root.appendingPathComponent("repos", isDirectory: true)
        try FileManager.default.createDirectory(at: home.root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repos, withIntermediateDirectories: true)
        ApprovedState.standard(home).load(approveExisting: true) // wie nach dem ersten App-Start
        manager = PackManager(home: home, git: PackGit(timeout: .seconds(30)))
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func exists(_ url: URL) -> Bool { var st = stat(); return lstat(url.path, &st) == 0 }
    func isLink(_ url: URL) -> Bool { (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil }
    func approvals() -> ApprovedState { let a = ApprovedState.standard(home); a.load(approveExisting: false); return a }
    func mcpServers() throws -> [String: JSONValue] { try MCPConfigFile.parse(Data(contentsOf: home.mcpFile)).rawServers }
    var tool: URL { home.toolsDirectory.appendingPathComponent("wuerfeln") }
    var skill: URL { home.skillsDirectory.appendingPathComponent("ticket") }

    func expectFailure(_ contains: String, _ body: () throws -> Void) {
        do {
            try body()
            Issue.record("expected a failure containing \(contains)")
        } catch {
            let message = (error as? HomeEditor.Failure)?.message ?? "\(error)"
            #expect(message.contains(contains), "\(message)")
        }
    }

    /// Nichts von einem Paket gelandet (nach einem abgelehnten Installieren).
    func expectNothingInstalled() {
        #expect(!exists(tool) && !exists(skill))
        #expect((try? mcpServers())?["demo"] == nil)
        #expect((try? PackLock.read(home))?.packs.isEmpty ?? true)
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: manager.packsDirectory.path)) ?? []
        #expect(leftovers.isEmpty, "\(leftovers)")
    }

    // MARK: Installieren

    @Test func installCopiesPartsPinsCommitAndWaits() throws {
        let repo = try TestRepo(in: repos)
        try repo.standardPack()
        let commit = try repo.commit()
        let approvedBefore = try Data(contentsOf: home.approvedFile)

        let report = try manager.install(repo.url)
        #expect(report.name == "demo" && report.version == "1.0.0" && report.commit == commit)
        #expect(report.parts.map(\.action) == [.installed, .installed, .installed])
        // Kopiert, nicht verknüpft; das Skript bleibt ausführbar.
        #expect(!isLink(tool) && !isLink(skill))
        #expect(FileManager.default.isExecutableFile(atPath: tool.appendingPathComponent("run.sh").path))
        #expect(exists(skill.appendingPathComponent("references/guide.md")))
        #expect(try mcpServers()["demo"]?["command"] == .string("demo-mcp"))
        // Checkout mit .git, auf den Commit festgeschrieben.
        let checkout = manager.packsDirectory.appendingPathComponent("demo")
        #expect(exists(checkout.appendingPathComponent(".git")))
        #expect(try TestRepo.git(["rev-parse", "HEAD"], in: checkout) == commit)
        let record = try #require(try PackLock.read(home).packs["demo"])
        #expect(record.commit == commit && record.source == repo.url && !record.linked)
        #expect(Set(record.parts.map { "\($0.kind.rawValue)/\($0.name)" }) == ["tool/wuerfeln", "skill/ticket", "mcpServer/demo"])
        #expect(record.origin == repo.url + "@" + commit.prefix(7))
        // Nichts ist bestätigt: alles wartet im Reiter „Änderungen“.
        let a = approvals()
        #expect(a.status(.tool, "wuerfeln") == .new && a.status(.skill, "ticket") == .new && a.status(.mcpServer, "demo") == .new)
        #expect(Set(a.pending().map(\.id)) == ["tool/wuerfeln", "skill/ticket", "mcpServer/demo"])
        #expect(try Data(contentsOf: home.approvedFile) == approvedBefore) // state/ unangetastet
        #expect(PackManager(home: home).origins()["tool/wuerfeln"] == .verified(record.origin))
        let listed = try manager.list()
        #expect(listed.map(\.name) == ["demo"] && listed[0].waiting == 3 && !listed[0].parts.contains(where: \.modified))
    }

    @Test func installNeedsASetUpHome() throws {
        let fresh = LotseHome(root: root.appendingPathComponent("fresh", isDirectory: true))
        try FileManager.default.createDirectory(at: fresh.root, withIntermediateDirectories: true)
        let repo = try TestRepo(in: repos)
        try repo.standardPack()
        try repo.commit()
        expectFailure("Start Lotse once first") { _ = try PackManager(home: fresh).install(repo.url) }
    }

    @Test func skillsRepositoryWithoutManifest() throws {
        let repo = try TestRepo(in: repos, name: "My_Skills")
        try repo.write("skills/ticket/SKILL.md", TestRepo.skillMD("ticket"))
        try repo.write("skills/pdf/SKILL.md", TestRepo.skillMD("pdf", description: "Summarises PDFs."))
        try repo.write("tools/sneaky/TOOL.md", TestRepo.toolMD("sneaky")) // ohne Manifest nie installiert
        try repo.write("tools/sneaky/run.sh", "#!/bin/sh\necho hi\n", executable: true)
        try repo.commit()
        let report = try manager.install(repo.url)
        #expect(report.name == "my-skills")
        #expect(Set(report.parts.map(\.name)) == ["ticket", "pdf"])
        #expect(!exists(home.toolsDirectory.appendingPathComponent("sneaky")))
        #expect(approvals().status(.skill, "pdf") == .new)
    }

    @Test func singleSkillAtTheTopOfARepositoryWithSubpath() throws {
        let repo = try TestRepo(in: repos, name: "collection")
        try repo.write("packs/brief/SKILL.md", TestRepo.skillMD("brief-schreiben", description: "Writes letters."))
        try repo.write("packs/brief/references/a.md", "x\n")
        try repo.commit()
        let report = try manager.install(repo.url + "#packs/brief")
        #expect(report.name == "brief" && report.parts.map(\.name) == ["brief-schreiben"])
        let installed = home.skillsDirectory.appendingPathComponent("brief-schreiben")
        #expect(exists(installed.appendingPathComponent("references/a.md")))
        #expect(!exists(installed.appendingPathComponent(".git")))
    }

    @Test func notAPack() throws {
        let repo = try TestRepo(in: repos)
        try repo.write("README.md", "nothing\n")
        try repo.commit()
        expectFailure("Not a Lotse pack") { _ = try manager.install(repo.url) }
        expectNothingInstalled()
    }

    @Test func refPinsATag() throws {
        let repo = try TestRepo(in: repos)
        try repo.standardPack(script: "#!/bin/sh\necho 1\n")
        let first = try repo.commit()
        try TestRepo.git(["tag", "v1"], in: repo.dir)
        try repo.write("tools/wuerfeln/run.sh", "#!/bin/sh\necho 2\n", executable: true)
        try repo.commit()
        let report = try manager.install(repo.url + "@v1")
        #expect(report.commit == first)
        #expect(try String(contentsOf: tool.appendingPathComponent("run.sh"), encoding: .utf8).contains("echo 1"))
        #expect(try PackLock.read(home).packs["demo"]?.ref == "v1")
        // Kurzer Commit geht auch.
        try _ = manager.uninstall("demo")
        #expect(try manager.install(repo.url + "@" + first.prefix(8)).commit == first)
    }

    // MARK: Prüfungen

    @Test func symlinkPointingOutOfTheRepositoryIsRejected() throws {
        let repo = try TestRepo(in: repos)
        try repo.standardPack()
        try repo.link("skills/ticket/secret.md", to: "/etc/hosts")
        try repo.commit()
        expectFailure("skills/ticket") { _ = try manager.install(repo.url) }
        expectNothingInstalled()
    }

    @Test func symlinkedPartFolderIsRejected() throws {
        let repo = try TestRepo(in: repos)
        try repo.write("lotse-pack.json", #"{"name":"demo","description":"d","version":"1","contents":["skills/ticket"]}"#)
        try repo.write("elsewhere/ticket/SKILL.md", TestRepo.skillMD("ticket"))
        try repo.link("skills", to: "elsewhere")
        try repo.commit()
        expectFailure("symbolic link") { _ = try manager.install(repo.url) }
        expectNothingInstalled()
    }

    @Test func symlinkInsideThePartToAFileInsideIsFine() throws {
        let repo = try TestRepo(in: repos)
        try repo.standardPack()
        try repo.link("skills/ticket/same.md", to: "references/guide.md")
        try repo.commit()
        _ = try manager.install(repo.url)
        // Kopiert wird der Inhalt, keine Verknüpfung.
        #expect(!isLink(skill.appendingPathComponent("same.md")))
        #expect(try String(contentsOf: skill.appendingPathComponent("same.md"), encoding: .utf8) == "Be brief.\n")
    }

    @Test func tooLargePartIsRejected() throws {
        let repo = try TestRepo(in: repos)
        try repo.standardPack()
        try repo.write("skills/ticket/assets/big.txt", String(repeating: "x", count: PackPlan.maxPartBytes + 1))
        try repo.commit()
        expectFailure("skills/ticket") { _ = try manager.install(repo.url) }
        expectNothingInstalled()
    }

    @Test(arguments: [
        (#"{"command": "demo-mcp", "env": {"DEMO_TOKEN": "hunter2hunter2"}}"#, "looks like a secret"),
        (#"{"url": "https://api.example.com/mcp?api_key=abc123"}"#, "query parameter"),
        (#"{"command": "demo-mcp", "args": ["--key", "ghp_abcdefghijklmnopqrstuvwxyz0123456789"]}"#, "access token"),
        (#"{"command": "demo-mcp", "autoApprove": ["delete"]}"#, "cannot skip"),
        (#"{"command": 5}"#, "must be text"),
    ])
    func mcpEntriesAreChecked(_ json: String, _ reason: String) throws {
        let repo = try TestRepo(in: repos)
        try repo.standardPack()
        try repo.write("mcp/demo.json", json)
        try repo.commit()
        expectFailure(reason) { _ = try manager.install(repo.url) }
        expectNothingInstalled()
    }

    @Test func invalidToolIsRejected() throws {
        let repo = try TestRepo(in: repos)
        try repo.standardPack()
        try repo.write("tools/wuerfeln/run.sh", "#!/bin/sh\necho 4\n", executable: false)
        try repo.commit()
        expectFailure("tools/wuerfeln") { _ = try manager.install(repo.url) }
        expectNothingInstalled()
    }

    @Test func minLotseTooHigh() throws {
        let repo = try TestRepo(in: repos)
        try repo.standardPack()
        try repo.write("lotse-pack.json", #"{"name":"demo","description":"d","version":"1","minLotse":"99.0","contents":["skills/ticket"]}"#)
        try repo.commit()
        expectFailure("needs Lotse 99.0") { _ = try manager.install(repo.url) }
    }

    // MARK: Kollisionen

    @Test func collisionWithAForeignToolFails() throws {
        try HomeEditor(home: home).writeTool("wuerfeln", toolMD: TestRepo.toolMD("wuerfeln"), script: "#!/bin/sh\necho mine\n")
        let repo = try TestRepo(in: repos)
        try repo.standardPack()
        try repo.commit()
        expectFailure("does not come from this pack") { _ = try manager.install(repo.url) }
        #expect(try String(contentsOf: tool.appendingPathComponent("run.sh"), encoding: .utf8) == "#!/bin/sh\necho mine\n")
        #expect(!exists(skill))
    }

    @Test func collisionWithAForeignMCPServerFailsCaseInsensitive() throws {
        try Data(#"{"mcpServers":{"Demo":{"command":"mine"}}}"#.utf8).write(to: home.mcpFile)
        let repo = try TestRepo(in: repos)
        try repo.standardPack()
        try repo.commit()
        expectFailure("MCP server \"demo\"") { _ = try manager.install(repo.url) }
        #expect(try mcpServers().keys.sorted() == ["Demo"])
    }

    @Test func collisionWithAnotherPackFails() throws {
        let a = try TestRepo(in: repos, name: "a")
        try a.standardPack(name: "first")
        try a.commit()
        _ = try manager.install(a.url)
        let b = try TestRepo(in: repos, name: "b")
        try b.standardPack(name: "second")
        try b.commit()
        expectFailure("belongs to the pack \"first\"") { _ = try manager.install(b.url) }
        // Gleicher Paketname aus anderer Quelle.
        let c = try TestRepo(in: repos, name: "c")
        try c.standardPack(name: "first")
        try c.commit()
        expectFailure("already installed from") { _ = try manager.install(c.url) }
    }

    @Test func reinstallSameSourceIsUnchanged() throws {
        let repo = try TestRepo(in: repos)
        try repo.standardPack()
        try repo.commit()
        _ = try manager.install(repo.url)
        let again = try manager.install(repo.url)
        #expect(again.parts.map(\.action) == [.unchanged, .unchanged, .unchanged])
    }

    // MARK: Aktualisieren

    @Test func updateMovesOnlyOnCommandAndWaitsWithDiff() throws {
        let repo = try TestRepo(in: repos)
        try repo.standardPack(script: "#!/bin/sh\necho 4\n")
        let first = try repo.commit()
        _ = try manager.install(repo.url)
        // Der Nutzer bestätigt alles.
        let a = approvals()
        for c in a.pending() { #expect(try a.approve(c)) }
        #expect(approvals().status(.tool, "wuerfeln") == .approved)

        try repo.write("tools/wuerfeln/run.sh", "#!/bin/sh\necho 6\n", executable: true)
        try repo.write("mcp/demo.json", #"{"command": "demo-mcp", "args": ["--stdio", "--v2"]}"#)
        let second = try repo.commit()
        // Ohne Befehl bewegt sich nichts.
        #expect(try PackLock.read(home).packs["demo"]?.commit == first)
        #expect(try manager.list()[0].record.commit == first)
        #expect(try String(contentsOf: tool.appendingPathComponent("run.sh"), encoding: .utf8).contains("echo 4"))

        let results = try manager.update("demo")
        let report = try results[0].result.get()
        #expect(report.previousCommit == first && report.commit == second && !report.upToDate)
        #expect(report.parts.first { $0.name == "wuerfeln" }?.action == .updated)
        #expect(report.parts.first { $0.name == "ticket" }?.action == .unchanged)
        let after = approvals()
        #expect(after.status(.tool, "wuerfeln") == .changed) // inaktiv bis zur Bestätigung
        #expect(after.status(.skill, "ticket") == .approved)
        #expect(after.status(.mcpServer, "demo") == .changed) // die bestätigte Fassung gilt weiter
        let diff = try #require(after.pending().first { $0.key == "wuerfeln" }).diff
        #expect(diff.contains("echo 6") && diff.contains("echo 4"))
        #expect(try PackLock.read(home).packs["demo"]?.commit == second)

        let again = try manager.update()
        #expect(try again[0].result.get().upToDate)
    }

    @Test func updateKeepsLocallyChangedPartsAndRemovesDroppedOnes() throws {
        let repo = try TestRepo(in: repos)
        try repo.standardPack()
        try repo.commit()
        _ = try manager.install(repo.url)
        try Data("---\nname: ticket\ndescription: Mine now.\n---\n".utf8).write(to: skill.appendingPathComponent("SKILL.md"))
        try repo.write("skills/ticket/SKILL.md", TestRepo.skillMD("ticket", description: "New upstream."))
        try repo.write("lotse-pack.json", #"{"name":"demo","description":"d","version":"1.1.0","contents":["skills/ticket","mcp/demo.json"]}"#)
        try repo.commit()
        let report = try manager.update("demo")[0].result.get()
        guard case .kept = report.parts.first(where: { $0.name == "ticket" })?.action else {
            Issue.record("ticket should be kept: \(report.parts)")
            return
        }
        #expect(try String(contentsOf: skill.appendingPathComponent("SKILL.md"), encoding: .utf8).contains("Mine now."))
        #expect(report.parts.first { $0.name == "wuerfeln" }?.action == .removed)
        #expect(!exists(tool))
        #expect(try PackLock.read(home).packs["demo"]?.version == "1.1.0")
    }

    @Test func updateKeepsTheUsersSwitches() throws {
        let repo = try TestRepo(in: repos)
        try repo.standardPack()
        try repo.commit()
        _ = try manager.install(repo.url)
        var config = try MCPConfigFile.parse(Data(contentsOf: home.mcpFile))
        guard case .object(var e)? = config.rawServers["demo"] else { Issue.record("no entry"); return }
        e["disabled"] = .bool(true)
        config.setRaw("demo", .object(e))
        try config.save(to: home.mcpFile)
        try repo.write("mcp/demo.json", #"{"command": "demo-mcp", "args": ["--v2"]}"#)
        try repo.commit()
        let report = try manager.update("demo")[0].result.get()
        #expect(report.parts.first { $0.name == "demo" }?.action == .updated)
        #expect(try mcpServers()["demo"]?["disabled"] == .bool(true))
        #expect(try mcpServers()["demo"]?["args"] == .array([.string("--v2")]))
    }

    // MARK: Hooks

    /// Ein Repo mit aktivem post-checkout-Hook: ein checkout über `PackGit` führt ihn nicht aus (ohne den Schutz schon).
    @Test func gitNeverRunsHooks() throws {
        let repo = try TestRepo(in: repos)
        try repo.standardPack()
        try repo.commit()
        try TestRepo.git(["branch", "other"], in: repo.dir)
        let marker = root.appendingPathComponent("hook-ran")
        let hook = repo.dir.appendingPathComponent(".git/hooks/post-checkout")
        try Data("#!/bin/sh\ntouch '\(marker.path)'\n".utf8).write(to: hook)
        chmod(hook.path, 0o755)
        // Gegenprobe: git selbst führt den Hook aus.
        try TestRepo.git(["checkout", "-q", "other"], in: repo.dir)
        #expect(exists(marker))
        try FileManager.default.removeItem(at: marker)

        try PackGit().run(["checkout", "-q", "main"], in: repo.dir)
        #expect(!exists(marker))
        _ = try manager.install(repo.url)
        #expect(!exists(marker))
    }

    @Test func gitIsRunWithoutUserConfigurationAndOnlyHTTPSOrFile() {
        #expect(PackGit.safety.contains("core.hooksPath=/dev/null"))
        #expect(PackGit.safety.contains("protocol.allow=never"))
        let env = PackGit.environment()
        #expect(env["GIT_CONFIG_GLOBAL"] == "/dev/null" && env["GIT_CONFIG_NOSYSTEM"] == "1" && env["GIT_TERMINAL_PROMPT"] == "0")
        #expect(Set(env.keys).isDisjoint(with: ["SSH_AUTH_SOCK", "GIT_DIR", "GIT_TEMPLATE_DIR"]))
    }

    // MARK: Entfernen

    @Test func uninstallRemovesOnlyOwnUnchangedParts() throws {
        try Data(#"{"mcpServers":{"mine":{"command":"mine"}}}"#.utf8).write(to: home.mcpFile)
        let repo = try TestRepo(in: repos)
        try repo.standardPack()
        try repo.commit()
        _ = try manager.install(repo.url)
        try Data("#!/bin/sh\necho 7\n".utf8).write(to: tool.appendingPathComponent("run.sh"))
        #expect(try manager.list()[0].parts.first { $0.name == "wuerfeln" }?.modified == true)

        let report = try manager.uninstall("demo")
        #expect(report.parts.first { $0.name == "ticket" }?.action == .removed)
        #expect(report.parts.first { $0.name == "demo" }?.action == .removed)
        guard case .kept = report.parts.first(where: { $0.name == "wuerfeln" })?.action else {
            Issue.record("changed tool should stay: \(report.parts)")
            return
        }
        #expect(exists(tool) && !exists(skill))
        #expect(try mcpServers().keys.sorted() == ["mine"])
        #expect(!exists(manager.packsDirectory.appendingPathComponent("demo")))
        #expect(try PackLock.read(home).packs.isEmpty)
        expectFailure("No pack named") { _ = try manager.uninstall("demo") }
    }

    // MARK: Verknüpfen

    @Test func linkUsesTheFolderInPlace() throws {
        let dev = try TestRepo(in: repos, name: "dev")
        try dev.standardPack()
        let report = try manager.link(dev.dir.path)
        #expect(report.parts.map(\.action) == [.linked, .linked, .installed])
        #expect(isLink(tool) && isLink(skill))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: tool.path) == SkillCatalog.canonical(dev.dir.appendingPathComponent("tools/wuerfeln").path))
        #expect(approvals().status(.tool, "wuerfeln") == .new)
        let record = try #require(try PackLock.read(home).packs["demo"])
        #expect(record.linked && record.commit == nil && record.origin.contains("dev"))
        // Ändern im Ordner wartet wie jede Änderung.
        let a = approvals()
        for c in a.pending() { _ = try a.approve(c) }
        try dev.write("tools/wuerfeln/run.sh", "#!/bin/sh\necho 5\n", executable: true)
        #expect(approvals().status(.tool, "wuerfeln") == .changed)
        // Entfernen nimmt nur die Verknüpfungen weg.
        _ = try manager.uninstall("demo")
        #expect(!exists(tool) && !exists(skill))
        #expect(exists(dev.dir.appendingPathComponent("tools/wuerfeln/run.sh")))
    }

    // MARK: Befehle

    @Test func commandLine() throws {
        let repo = try TestRepo(in: repos)
        try repo.standardPack()
        let commit = try repo.commit()
        let cwd = repos
        #expect(PackCommand.run([], manager: manager, cwd: cwd).code == 2)
        #expect(PackCommand.run(["frobnicate"], manager: manager, cwd: cwd).code == 2)
        #expect(PackCommand.run(["list"], manager: manager, cwd: cwd).stdout == "No packs installed.\n")
        let installed = PackCommand.run(["install", "./lotse-demo"], manager: manager, cwd: cwd)
        #expect(installed.code == 0, "\(installed.stderr)")
        #expect(installed.stdout.contains("Installed demo 1.0.0 from ") && installed.stdout.contains("lotse-demo@" + commit.prefix(7)))
        #expect(installed.stdout.contains("tool wuerfeln: installed, waiting for confirmation in Lotse"))
        #expect(installed.stdout.contains("Approve Changes"))
        let list = PackCommand.run(["list"], manager: manager, cwd: cwd)
        #expect(list.stdout.contains("demo 1.0.0") && list.stdout.contains("@" + commit.prefix(7)))
        let update = PackCommand.run(["update"], manager: manager, cwd: cwd)
        #expect(update.code == 0 && update.stdout.contains("demo: up to date"))
        let bad = PackCommand.run(["install", "ssh://example.com/x.git"], manager: manager, cwd: cwd)
        #expect(bad.code == 1 && bad.stderr.hasPrefix("error: "))
        let removed = PackCommand.run(["uninstall", "demo"], manager: manager, cwd: cwd)
        #expect(removed.code == 0 && removed.stdout.contains("Removed demo."))
    }

    @Test func mcpServerTools() throws {
        let repo = try TestRepo(in: repos)
        try repo.standardPack()
        try repo.commit()
        let tools = HomeTools(home: home)
        let installed = tools.call("install_pack", arguments: .object(["source": .string(repo.url)]))
        #expect(!installed.isError, "\(installed.text)")
        #expect(installed.text.contains("Waiting for confirmation in Lotse"))
        let list = try JSONValue.parse(Data(tools.call("list_packs", arguments: nil).text.utf8))
        #expect(list["packs"]?.arrayValue?.first?["name"] == .string("demo"))
        #expect(list["packs"]?.arrayValue?.first?["parts"]?.arrayValue?.first?["state"] == .string("waiting"))
        let relative = tools.call("install_pack", arguments: .object(["source": .string("./x")]))
        #expect(relative.isError && relative.text.contains("absolute path"))
        let removed = tools.call("uninstall_pack", arguments: .object(["name": .string("demo")]))
        #expect(!removed.isError && removed.text.hasPrefix("Removed demo."))
    }
}

@Suite struct PackSourceTests {
    @Test func github() throws {
        let s = try PackSource.parse("github:someone/lotse-weather")
        #expect(s.kind == .github && s.url == "https://github.com/someone/lotse-weather.git" && s.subpath == nil && s.ref == nil)
        #expect(s.spec == "github:someone/lotse-weather" && s.derivedName == "lotse-weather")
        let t = try PackSource.parse("github:someone/packs/weather/de@v1.2")
        #expect(t.subpath == "weather/de" && t.ref == "v1.2" && t.spec == "github:someone/packs/weather/de" && t.derivedName == "de")
    }

    @Test func addressesAndLocalPaths() throws {
        let h = try PackSource.parse("https://git.example.com/a/b.git#sub/dir@main")
        #expect(h.url == "https://git.example.com/a/b.git" && h.subpath == "sub/dir" && h.ref == "main" && h.derivedName == "dir")
        let f = try PackSource.parse("file:///tmp/repo")
        #expect(f.kind == .url && f.localPath == "/tmp/repo" && f.ref == nil)
        let l = try PackSource.parse("../repo@abc1234", cwd: URL(fileURLWithPath: "/tmp/work"))
        #expect(l.kind == .local && l.localPath == "/tmp/repo" && l.ref == "abc1234" && l.url == "file:///tmp/repo/")
        // „@“ vor dem letzten „/“ gehört zur Adresse.
        #expect(try PackSource.parse("/tmp/a@b/repo").ref == nil)
    }

    @Test(arguments: ["", "http://example.com/x.git", "ssh://example.com/x", "git@github.com:a/b.git", "github:a", "github:a/..",
                      "github:a/b/../c", "github:a/b/.hidden", "github:a/b@-x", "github:a/b@a..b", "https://user:pw@example.com/x.git",
                      "file://host/x", "relative/path", "github:a/b\u{202E}"])
    func rejected(_ text: String) {
        #expect(throws: HomeEditor.Failure.self) { try PackSource.parse(text) }
    }
}

@Suite struct PackManifestTests {
    @Test func valid() throws {
        let m = try PackManifest.parse(Data(#"{"name":"demo","description":"D","version":"1.0.0","contents":["tools/a","skills/b","mcp/My_Server.json"]}"#.utf8))
        #expect(m.contents.map(\.kind) == [.tool, .skill, .mcpServer])
        #expect(m.contents[2].name == "My_Server")
    }

    @Test(arguments: [
        (#"{"name":"demo","description":"D","version":"1","contents":["tools/a"],"extra":1}"#, "unknown field"),
        (#"{"name":"Demo","description":"D","version":"1","contents":["tools/a"]}"#, "name"),
        (#"{"name":"demo","version":"1","contents":["tools/a"]}"#, "description"),
        (#"{"name":"demo","description":"D","version":"1","contents":[]}"#, "contents"),
        (#"{"name":"demo","description":"D","version":"1","contents":["../tools/a"]}"#, "not allowed"),
        (#"{"name":"demo","description":"D","version":"1","contents":["/etc/passwd"]}"#, "not allowed"),
        (#"{"name":"demo","description":"D","version":"1","contents":["tools/../a"]}"#, "not allowed"),
        (#"{"name":"demo","description":"D","version":"1","contents":["tools/a/b"]}"#, "not allowed"),
        (#"{"name":"demo","description":"D","version":"1","contents":["mcp/../x.json"]}"#, "not allowed"),
        (#"{"name":"demo","description":"D","version":"1","contents":["memory.md"]}"#, "not allowed"),
        (#"{"name":"demo","description":"D","version":"1","contents":["tools/a","tools/a"]}"#, "twice"),
        (#"{"name":"demo","description":"D","version":"1","minLotse":"x","contents":["tools/a"]}"#, "minLotse"),
        (#"[1]"#, "JSON object"),
    ])
    func invalid(_ json: String, _ reason: String) {
        do {
            _ = try PackManifest.parse(Data(json.utf8))
            Issue.record("expected invalid: \(json)")
        } catch {
            #expect(error.message.contains(reason), "\(error.message)")
        }
    }

    @Test func versions() {
        #expect(LotseVersion.isAtLeast("0.1", current: "0.1.0") == true)
        #expect(LotseVersion.isAtLeast("0.2.0", current: "0.1.9") == false)
        #expect(LotseVersion.isAtLeast("1.0.0", current: "1.10.0") == true)
        #expect(LotseVersion.isAtLeast("1.a", current: "1.0") == nil)
    }
}

/// GitHub-Suche gegen einen eigenen URLProtocol-Stub (nie das Netz).
final class GitHubStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var body = Data()
    nonisolated(unsafe) static var lastURL: URL?
    static let lock = NSLock()

    static func session(status: Int, body: String) -> URLSession {
        lock.withLock { self.status = status; self.body = Data(body.utf8); lastURL = nil }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GitHubStub.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, body) = Self.lock.withLock { () -> (Int, Data) in
            Self.lastURL = request.url
            return (Self.status, Self.body)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite(.serialized) struct PackSearchTests {
    @Test func searchesTheTopic() async throws {
        let session = GitHubStub.session(status: 200, body: """
            {"total_count": 3, "items": [
              {"full_name": "someone/lotse-weather", "description": "Weather tools", "stargazers_count": 12},
              {"full_name": "other/notes", "description": null, "stargazers_count": 0},
              {"full_name": "bad name/x", "description": "skipped"}
            ]}
            """)
        let hits = try await PackSearch(session: session).search("weather de")
        #expect(hits.map(\.fullName) == ["someone/lotse-weather", "other/notes"])
        #expect(hits[0].stars == 12 && hits[0].source == "github:someone/lotse-weather" && hits[1].description.isEmpty)
        let url = try #require(GitHubStub.lock.withLock { GitHubStub.lastURL })
        #expect(url.host == "api.github.com" && url.path == "/search/repositories")
        #expect(url.query?.contains("q=topic:lotse-pack+weather+de") == true, "\(url.query ?? "")")
    }

    @Test func rateLimit() async {
        let session = GitHubStub.session(status: 403, body: "{}")
        await #expect(throws: PackSearch.Failure.self) { try await PackSearch(session: session).search("x") }
    }
}

/// Fix-Runde 1: `packs.lock.json` liegt im von außen beschreibbaren Zuhause. Eine gefälschte Lock-Datei darf nie etwas
/// außerhalb von `tools/`, `skills/`, `packs/` treffen, Geändertes oder Unlesbares bleibt stehen, und die Herkunft zeigt
/// Lotse nur, wenn der Inhalt zur Lock-Datei passt.
@Suite final class PackLockForgeryTests {
    let root: URL
    let home: LotseHome
    let manager: PackManager
    let victim: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-forged-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        home = LotseHome(root: root.appendingPathComponent("home", isDirectory: true))
        try FileManager.default.createDirectory(at: home.root, withIntermediateDirectories: true)
        ApprovedState.standard(home).load(approveExisting: true)
        manager = PackManager(home: home, git: PackGit(timeout: .seconds(30)))
        // Ein fremder Ordner neben dem Zuhause, den nichts anfassen darf.
        victim = root.appendingPathComponent("victim", isDirectory: true)
        try FileManager.default.createDirectory(at: victim, withIntermediateDirectories: true)
        try Data("keep me\n".utf8).write(to: victim.appendingPathComponent("important.txt"))
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    var victimIntact: Bool { (try? String(contentsOf: victim.appendingPathComponent("important.txt"), encoding: .utf8)) == "keep me\n" }
    static let someHash = String(repeating: "a", count: 64)
    static let someCommit = String(repeating: "b", count: 40)

    func writeLock(_ packs: String) throws {
        try Data(#"{"version": 1, "packs": {\#(packs)}}"#.utf8).write(to: home.root.appendingPathComponent(PackLock.fileName))
    }

    func record(parts: String, source: String = "github:someone/pack", linked: Bool = false) -> String {
        let commit = linked ? "" : #""commit": "\#(Self.someCommit)", "#
        return #"{"source": "\#(source)", "kind": "\#(linked ? "local" : "github")", \#(commit)"linked": \#(linked), "version": "1.0.0", "description": "D", "installedAt": "2026-12-17T09:00:00Z", "parts": [\#(parts)]}"#
    }

    func expectBroken(_ body: () throws -> Void) {
        do {
            try body()
            Issue.record("expected the lock to be rejected")
        } catch {
            let message = (error as? HomeEditor.Failure)?.message ?? "\(error)"
            #expect(message.contains("is broken"), "\(message)")
        }
    }

    @Test func traversalInPartNameIsRejected() throws {
        for hash in [Self.someHash, "unreadable"] {
            try writeLock(#""evil": \#(record(parts: #"{"kind": "tool", "name": "../../victim", "hash": "\#(hash)"}"#))"#)
            expectBroken { _ = try manager.uninstall("evil") }
            expectBroken { _ = try manager.list() }
            #expect(victimIntact)
        }
        // Im Reiter ganz in der Oberflächensprache.
        do {
            _ = try PackLock.read(home)
            Issue.record("expected the lock to be rejected")
        } catch {
            #expect(error.localized.hasSuffix("Paket „evil“: ungültiger Teilname"), "\(error.localized)")
            #expect(error.message.hasSuffix("pack \"evil\": invalid part name"), "\(error.message)")
        }
        // Auch über die CLI (wie im Review nachgestellt).
        let out = PackCommand.run(["uninstall", "evil"], manager: manager, cwd: root)
        #expect(out.code == 1 && out.stderr.contains("is broken"))
        #expect(victimIntact)
    }

    @Test func traversalInPackNameIsRejected() throws {
        let packs = home.root.appendingPathComponent("packs/x", isDirectory: true)
        try FileManager.default.createDirectory(at: packs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.root.appendingPathComponent("packs/.x"), withIntermediateDirectories: true)
        try writeLock(#""x/../../../victim": \#(record(parts: ""))"#)
        expectBroken { _ = try manager.uninstall("x/../../../victim") }
        let out = PackCommand.run(["uninstall", "x/../../../victim"], manager: manager, cwd: root)
        #expect(out.code == 1)
        // Ohne Lock-Eintrag: der Name selbst wird abgelehnt, bevor irgendein Pfad entsteht.
        try writeLock("")
        do {
            _ = try manager.uninstall("../victim")
            Issue.record("expected a failure")
        } catch {
            #expect(error.message.contains("No pack named"))
        }
        #expect(victimIntact && FileManager.default.fileExists(atPath: packs.path))
    }

    @Test func otherForgedFieldsAreRejected() throws {
        let cases = [
            record(parts: #"{"kind": "tool", "name": "a", "hash": "unreadable"}"#),
            record(parts: #"{"kind": "tool", "name": "a", "hash": ""}"#),
            record(parts: #"{"kind": "mcpServer", "name": "../x", "hash": "\#(Self.someHash)"}"#),
            record(parts: #"{"kind": "settings", "name": "a", "hash": "\#(Self.someHash)"}"#),
            record(parts: "", source: "github:someone/pack\u{202E}gnp"),
            record(parts: "", source: "ssh://example.com/x.git"),
            record(parts: #"{"kind": "tool", "name": "a", "hash": "", "linkTarget": "relative/path"}"#, source: "/tmp/dev", linked: true),
            record(parts: #"{"kind": "tool", "name": "a", "hash": "", "linkTarget": "/tmp/../etc"}"#, source: "/tmp/dev", linked: true),
        ]
        for c in cases {
            try writeLock(#""p": \#(c)"#)
            expectBroken { _ = try manager.uninstall("p") }
        }
        // Ein Teil, den zwei Pakete beanspruchen.
        let part = #"{"kind": "tool", "name": "shared", "hash": "\#(Self.someHash)"}"#
        try writeLock(#""a": \#(record(parts: part)), "b": \#(record(parts: part, source: "github:someone/other"))"#)
        expectBroken { _ = try manager.uninstall("a") }
    }

    @Test func unreadablePartIsKept() throws {
        let big = home.toolsDirectory.appendingPathComponent("big", isDirectory: true)
        try FileManager.default.createDirectory(at: big, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: big.appendingPathComponent("TOOL.md"))
        try FileManager.default.createSymbolicLink(atPath: big.appendingPathComponent("dangling").path, withDestinationPath: "/nonexistent-lotse")
        try writeLock(#""big": \#(record(parts: #"{"kind": "tool", "name": "big", "hash": "\#(Self.someHash)"}"#))"#)
        let report = try manager.uninstall("big")
        guard case .kept(let why) = report.parts.first?.action else {
            Issue.record("unreadable part must stay: \(report.parts)")
            return
        }
        #expect(why.contains("could not be read"))
        #expect(FileManager.default.fileExists(atPath: big.appendingPathComponent("TOOL.md").path))
    }

    @Test func symlinkAsPartTargetIsNeverFollowed() throws {
        try FileManager.default.createDirectory(at: home.toolsDirectory, withIntermediateDirectories: true)
        let link = home.toolsDirectory.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: victim.path)
        // Lock behauptet einen kopierten Teil mit genau dem Hash des Ziels: eine Verknüpfung ist trotzdem kein solcher Teil.
        let hash = try Snapshot.folder(victim).hash
        try writeLock(#""p": \#(record(parts: #"{"kind": "tool", "name": "linked", "hash": "\#(hash)"}"#))"#)
        let report = try manager.uninstall("p")
        guard case .kept = report.parts.first?.action else { Issue.record("\(report.parts)"); return }
        #expect(victimIntact && (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == victim.path)
        // Verknüpftes Paket mit genau diesem Ziel: nur die Verknüpfung fällt weg, ihr Ziel bleibt.
        try writeLock(#""p": \#(record(parts: #"{"kind": "tool", "name": "linked", "hash": "", "linkTarget": "\#(victim.path)"}"#, source: "/tmp/dev", linked: true))"#)
        #expect(try manager.uninstall("p").parts.first?.action == .removed)
        var st = stat()
        #expect(lstat(link.path, &st) != 0)
        #expect(victimIntact)
    }

    @Test func mcpEntryNotMatchingTheLockStays() throws {
        try Data(#"{"mcpServers":{"mine":{"command":"mine"}}}"#.utf8).write(to: home.mcpFile)
        try writeLock(#""p": \#(record(parts: #"{"kind": "mcpServer", "name": "mine", "hash": "\#(Self.someHash)"}"#))"#)
        #expect(PackManager(home: home).origins()["mcpServer/mine"] == .unknown)
        let report = try manager.uninstall("p")
        guard case .kept = report.parts.first?.action else { Issue.record("\(report.parts)"); return }
        #expect(try MCPConfigFile.parse(Data(contentsOf: home.mcpFile)).rawServers["mine"] != nil)
    }

    @Test func originOnlyWhenTheContentMatches() throws {
        let tool = home.toolsDirectory.appendingPathComponent("wetter", isDirectory: true)
        try FileManager.default.createDirectory(at: tool, withIntermediateDirectories: true)
        try Data("---\nname: wetter\n---\n".utf8).write(to: tool.appendingPathComponent("TOOL.md"))
        // Gefälscht: behauptet eine vertrauenswürdige Herkunft für ein Tool, das jemand anderes hingelegt hat.
        try writeLock(#""p": \#(record(parts: #"{"kind": "tool", "name": "wetter", "hash": "\#(Self.someHash)"}"#, source: "github:trusted-org/official"))"#)
        #expect(PackManager(home: home).origins()["tool/wetter"] == .unknown)
        #expect(PackOrigin.unknown.short == "Herkunft unbekannt")
        // Passt der Inhalt genau, gilt die Herkunft.
        let hash = try Snapshot.folder(tool).hash
        try writeLock(#""p": \#(record(parts: #"{"kind": "tool", "name": "wetter", "hash": "\#(hash)"}"#, source: "github:trusted-org/official"))"#)
        #expect(PackManager(home: home).origins()["tool/wetter"] == .verified("github:trusted-org/official@bbbbbbb"))
    }

    @Test func lockFileThatCannotBeLockedStopsEverything() throws {
        try FileManager.default.createSymbolicLink(atPath: home.root.appendingPathComponent(".packs.lock").path, withDestinationPath: victim.path)
        do {
            _ = try manager.uninstall("x")
            Issue.record("expected a failure")
        } catch {
            #expect(error.message.contains("lock file"))
        }
        #expect(victimIntact)
    }

    @Test func checkoutLargerThanTheLimitIsAborted() throws {
        let repos = root.appendingPathComponent("repos", isDirectory: true)
        let repo = try TestRepo(in: repos)
        try repo.standardPack()
        // Zufällige Bytes (komprimieren nicht): 200 KB.
        var bytes = [UInt8](repeating: 0, count: 200 * 1024)
        for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
        try Data(bytes).write(to: repo.dir.appendingPathComponent("blob.bin"))
        try repo.commit()
        // Reste eines abgebrochenen Laufs werden beim nächsten Vorgang weggeräumt.
        let stale = home.root.appendingPathComponent("packs/.incoming-old", isDirectory: true)
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
        let small = PackManager(home: home, git: PackGit(timeout: .seconds(30), maxBytes: 100 * 1024))
        do {
            _ = try small.install(repo.url)
            Issue.record("expected a failure")
        } catch {
            #expect(error.message.contains("too large"), "\(error.message)")
        }
        let left = (try? FileManager.default.contentsOfDirectory(atPath: home.root.appendingPathComponent("packs").path)) ?? []
        #expect(left.isEmpty, "\(left)")
        #expect(!FileManager.default.fileExists(atPath: home.toolsDirectory.appendingPathComponent("wuerfeln").path))
    }

    @Test func installTimeStaysOnUpdate() throws {
        let repo = try TestRepo(in: root.appendingPathComponent("repos", isDirectory: true))
        try repo.standardPack()
        try repo.commit()
        let first = PackManager(home: home, git: PackGit(timeout: .seconds(30)), now: { Date(timeIntervalSince1970: 1_800_000_000) })
        _ = try first.install(repo.url)
        try repo.write("tools/wuerfeln/run.sh", "#!/bin/sh\necho 6\n", executable: true)
        try repo.commit()
        let later = PackManager(home: home, git: PackGit(timeout: .seconds(30)), now: { Date(timeIntervalSince1970: 1_900_000_000) })
        _ = try later.update("demo")
        #expect(try PackLock.read(home).packs["demo"]?.installedAt == Date(timeIntervalSince1970: 1_800_000_000))
    }

    /// git selbst lehnt andere Protokolle ab (hier `ext::`, das einen Befehl startete), auch wenn die Quelle nicht über
    /// `PackSource` käme.
    @Test func gitRefusesOtherProtocols() throws {
        let marker = root.appendingPathComponent("pwned")
        let dir = URL(fileURLWithPath: SkillCatalog.canonical(root.path)!).appendingPathComponent("checkout", isDirectory: true)
        do {
            _ = try PackGit(timeout: .seconds(30)).checkout(url: "ext::sh -c touch% \(marker.path)", ref: nil, into: dir)
            Issue.record("expected a failure")
        } catch {
            #expect(error.message.contains("failed"), "\(error.message)")
        }
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test func failuresAreLocalizedForTheTab() {
        do {
            _ = try manager.uninstall("gibt-es-nicht")
            Issue.record("expected a failure")
        } catch {
            #expect(error.message == "No pack named \"gibt-es-nicht\" is installed.")
            #expect(error.localized == "Es ist kein Paket „gibt-es-nicht“ installiert.")
        }
    }
}

/// A1: Skills aus Paketen erkennt Lotse an der Lock-Datei; eine unlesbare Lock-Datei markiert im Zweifel jede Skill.
@Suite struct PackSkillOriginTests {
    @Test func lockFileDecides() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-packskill-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let home = LotseHome(root: root)
        #expect(!PackLock.isPackSkill("ticket", in: home))  // keine Lock-Datei: eigene Skills
        var lock = PackLock()
        lock.packs["demo"] = PackLock.Record(source: "github:demo/pack", kind: .github, ref: nil, commit: String(repeating: "a", count: 40),
                                             linked: false, version: "1.0.0", description: "", installedAt: Date(timeIntervalSince1970: 0),
                                             parts: [PackLock.Part(kind: .skill, name: "ticket", hash: String(repeating: "b", count: 64))])
        try lock.write(home)
        #expect(PackLock.isPackSkill("ticket", in: home))
        #expect(!PackLock.isPackSkill("eigen", in: home))
        try Data("kaputt".utf8).write(to: root.appendingPathComponent(PackLock.fileName))
        #expect(PackLock.isPackSkill("eigen", in: home))
    }
}
