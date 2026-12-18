import Foundation
import Testing
@testable import LotseCore

/// Temp-Ordner je Test; nie `~/.lotse` oder `~/.config/lotse`.
private func tempFolder(_ prefix: String = "lotse-home") throws -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d.resolvingSymlinksInPath()
}

private func write(_ text: String, _ url: URL, mode: Int16? = nil) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
    if let mode { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path) }
}

private func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

private func mode(_ url: URL) -> Int? { (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue }

@Suite struct SHA256Tests {
    @Test func knownVectors() {
        #expect(SHA256.hex(Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(SHA256.hex(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(SHA256.hex(Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8))
            == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        #expect(SHA256.hex(Data(repeating: UInt8(ascii: "a"), count: 1_000_000))
            == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    /// In Stücken beliebiger Größe gefüttert, über Blockgrenzen (55, 56, 63, 64, 65 Bytes) hinweg, gleich wie am Stück.
    @Test func chunkedEqualsWhole() {
        for length in [0, 1, 55, 56, 63, 64, 65, 127, 128, 1000] {
            let data = Data((0..<length).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
            var h = SHA256()
            var i = 0, step = 1
            while i < data.count {
                let end = min(data.count, i + step)
                h.update(data[i..<end])
                i = end; step = step % 7 + 3
            }
            #expect(h.finalize() == SHA256.hex(data))
        }
    }
}

@Suite struct LotseHomeTests {
    let home = URL(fileURLWithPath: "/Users/beispiel", isDirectory: true)

    @Test func defaultIsDotLotse() {
        let h = LotseHome.resolve(environment: [:], home: home)
        #expect(h.root.path == "/Users/beispiel/.lotse")
        #expect(h.settingsFile.path == "/Users/beispiel/.lotse/settings.json")
        #expect(h.mcpFile.lastPathComponent == "mcp.json" && h.instructionsFile.lastPathComponent == "instructions.md")
        #expect(h.memoryFile.lastPathComponent == "memory.md")
        #expect(h.skillsDirectory.path == "/Users/beispiel/.lotse/skills" && h.toolsDirectory.path == "/Users/beispiel/.lotse/tools")
        #expect(h.approvedFile.path == "/Users/beispiel/.lotse/state/approved.json")
        #expect(h.approvedCopies.path == "/Users/beispiel/.lotse/state/approved")
        #expect(LotseHome.legacyDirectory(home: home).path == "/Users/beispiel/.config/lotse")
    }

    @Test func environmentOverrides() {
        #expect(LotseHome.resolve(environment: ["LOTSE_HOME": "/tmp/profil-a"], home: home).root.path == "/tmp/profil-a")
        #expect(LotseHome.resolve(environment: ["LOTSE_HOME": "~/profile/b"], home: home).root.path == "/Users/beispiel/profile/b")
        #expect(LotseHome.resolve(environment: ["LOTSE_HOME": "  "], home: home).root.path == "/Users/beispiel/.lotse")
    }
}

@Suite struct HomeMigrationTests {
    struct Dirs { let legacy: URL; let home: LotseHome }

    func dirs() throws -> Dirs {
        let base = try tempFolder("lotse-move")
        return Dirs(legacy: base.appendingPathComponent(".config/lotse", isDirectory: true),
                    home: LotseHome(root: base.appendingPathComponent(".lotse", isDirectory: true)))
    }

    func oldFiles(_ d: Dirs) throws {
        try write(#"{"customInstructions":"Sprich mich mit Vornamen an.","maxSteps":7,"zukunft":{"a":1}}"#,
                  d.legacy.appendingPathComponent("settings.json"), mode: 0o644)
        try write(#"{"mcpServers":{"kalender":{"command":"kalender-mcp"}}}"#, d.legacy.appendingPathComponent("mcp.json"), mode: 0o600)
        try write("- Nutzt PhpStorm.\n", d.legacy.appendingPathComponent("memory.md"), mode: 0o600)
    }

    func checkMoved(_ d: Dirs) throws {
        let settings = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: d.home.settingsFile)) as? [String: Any])
        #expect(settings["customInstructions"] == nil && settings["maxSteps"] as? Int == 7 && settings["zukunft"] != nil)
        #expect(read(d.home.instructionsFile) == "Sprich mich mit Vornamen an.")
        #expect(read(d.home.mcpFile) == #"{"mcpServers":{"kalender":{"command":"kalender-mcp"}}}"#)
        #expect(read(d.home.memoryFile) == "- Nutzt PhpStorm.\n")
        for f in [d.home.settingsFile, d.home.mcpFile, d.home.memoryFile, d.home.instructionsFile] { #expect(mode(f) == 0o600) }
        #expect(mode(d.home.root) == 0o700)
        for name in HomeMigration.files { #expect(!FileManager.default.fileExists(atPath: d.legacy.appendingPathComponent(name).path)) }
        #expect(read(d.legacy.appendingPathComponent("MOVED.txt"))?.contains(d.home.root.path) == true)
        // Nie gelöscht: die alten Dateien liegen unverändert in einer Sicherung am alten Ort (Gesamt-Review).
        let backups = try FileManager.default.contentsOfDirectory(atPath: d.legacy.path).filter { $0.hasPrefix(HomeMigration.backupPrefix) }
        func backedUp(_ name: String) -> String? { backups.lazy.compactMap { read(d.legacy.appendingPathComponent("\($0)/\(name)")) }.first }
        #expect(backedUp("settings.json")?.contains("customInstructions") == true)
        #expect(backedUp("mcp.json") == #"{"mcpServers":{"kalender":{"command":"kalender-mcp"}}}"#)
        #expect(backedUp("memory.md") == "- Nutzt PhpStorm.\n")
        #expect(backups.allSatisfy { mode(d.legacy.appendingPathComponent($0)) == 0o700 })
        #expect(!FileManager.default.fileExists(atPath: d.home.root.appendingPathComponent(".migrating").path))
        let hidden = try FileManager.default.contentsOfDirectory(atPath: d.home.root.path).filter { $0.contains("migrating") }
        #expect(hidden.isEmpty)
    }

    @Test func freshStartMovesNothing() throws {
        let d = try dirs()
        #expect(HomeMigration.run(home: d.home, legacy: d.legacy) == .nothing)
        #expect(!FileManager.default.fileExists(atPath: d.home.root.path))
    }

    @Test func movesFilesAndSplitsInstructions() throws {
        let d = try dirs()
        try oldFiles(d)
        #expect(HomeMigration.run(home: d.home, legacy: d.legacy) == .moved(["settings.json", "mcp.json", "memory.md", "instructions.md"]))
        try checkMoved(d)
        // Danach nie wieder vom alten Ort: auch eine neue Datei dort zieht nicht mehr um.
        try write("{}", d.legacy.appendingPathComponent("settings.json"))
        #expect(HomeMigration.run(home: d.home, legacy: d.legacy) == .nothing)
    }

    /// Die alten Dateien wandern in `backup-<datum>/` (Byte für Byte), MOVED.txt nennt den Ordner; gibt es dort schon eine
    /// gleichnamige Datei, wird nichts überschrieben, sondern ein neuer Ordner genommen.
    @Test func keepsTheOldFilesAsBackup() throws {
        let d = try dirs()
        try oldFiles(d)
        let original = try Data(contentsOf: d.legacy.appendingPathComponent("settings.json"))
        try write("älter", d.legacy.appendingPathComponent("backup-2026-12-17/memory.md"))
        let noon = try #require(ISO8601DateFormatter().date(from: "2026-12-17T12:00:00Z"))
        let day = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f.string(from: noon) }()
        guard case .moved = HomeMigration.run(home: d.home, legacy: d.legacy, now: noon) else { Issue.record("nicht umgezogen"); return }
        let dir = day == "2026-12-17" ? "backup-2026-12-17-2" : "backup-\(day)"
        #expect(try Data(contentsOf: d.legacy.appendingPathComponent("\(dir)/settings.json")) == original)
        #expect(read(d.legacy.appendingPathComponent("\(dir)/memory.md")) == "- Nutzt PhpStorm.\n")
        #expect(read(d.legacy.appendingPathComponent("backup-2026-12-17/memory.md")) == "älter")
        #expect(read(d.legacy.appendingPathComponent("MOVED.txt"))?.contains(dir) == true)
        #expect(read(d.legacy.appendingPathComponent("MOVED.txt"))?.contains("settings.json, mcp.json, memory.md") == true)
    }

    /// Ein Sicherungsordner, der eine Verknüpfung ist, wird nie genommen (Re-Review N3): die Dateien landen im nächsten echten
    /// Ordner, das Ziel der Verknüpfung bleibt leer, MOVED.txt nennt nur einen Ordner, den es gibt.
    @Test func symlinkedBackupDirectoryIsNeverUsed() throws {
        let d = try dirs()
        try oldFiles(d)
        let now = Date()
        let day = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f.string(from: now) }()
        let outside = d.legacy.deletingLastPathComponent().appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: d.legacy.appendingPathComponent("backup-\(day)"), withDestinationURL: outside)
        guard case .moved = HomeMigration.run(home: d.home, legacy: d.legacy, now: now) else { Issue.record("nicht umgezogen"); return }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
        #expect(read(d.legacy.appendingPathComponent("backup-\(day)-2/memory.md")) == "- Nutzt PhpStorm.\n")
        let moved = read(d.legacy.appendingPathComponent("MOVED.txt")) ?? ""
        #expect(moved.contains("backup-\(day)-2"))
    }

    /// MOVED.txt nennt nur, was wirklich in der Sicherung liegt (Re-Review 2, M4): eine alte Datei, die sich nicht verschieben
    /// lässt (hier gesperrt), bleibt liegen und steht nicht in der Liste; geht keine, nennt MOVED.txt keinen Ordner.
    @Test func movedFileListsOnlyWhatMoved() throws {
        let d = try dirs()
        try oldFiles(d)
        let memory = d.legacy.appendingPathComponent("memory.md")
        #expect(chflags(memory.path, UInt32(UF_IMMUTABLE)) == 0)
        defer { chflags(memory.path, 0) }
        guard case .moved = HomeMigration.run(home: d.home, legacy: d.legacy) else { Issue.record("nicht umgezogen"); return }
        #expect(read(memory) == "- Nutzt PhpStorm.\n")
        let text = read(d.legacy.appendingPathComponent("MOVED.txt")) ?? ""
        #expect(text.contains("settings.json, mcp.json") && !text.contains("memory.md"))
        let none = ApprovalTexts.movedFile("/home", backup: "backup-x", moved: [])
        #expect(!none.contains("backup-x"))
    }

    /// Ein ~/.lotse mit nur skills/ (aus V2 Aufgabe 4) ist kein Konflikt.
    @Test func existingSkillsFolderIsNoConflict() throws {
        let d = try dirs()
        try oldFiles(d)
        try write("---\nname: a\ndescription: b\n---\n", d.home.skillsDirectory.appendingPathComponent("a/SKILL.md"))
        guard case .moved = HomeMigration.run(home: d.home, legacy: d.legacy) else { Issue.record("nicht umgezogen"); return }
        #expect(read(d.home.instructionsFile) == "Sprich mich mit Vornamen an.")
    }

    @Test func withoutInstructionsNoFile() throws {
        let d = try dirs()
        try write(#"{"maxSteps":3,"customInstructions":""}"#, d.legacy.appendingPathComponent("settings.json"))
        #expect(HomeMigration.run(home: d.home, legacy: d.legacy) == .moved(["settings.json"]))
        #expect(!FileManager.default.fileExists(atPath: d.home.instructionsFile.path))
        #expect(read(d.home.settingsFile)?.contains("customInstructions") == false)
    }

    @Test func bothExistTouchesNothing() throws {
        let d = try dirs()
        try oldFiles(d)
        try write("{}", d.home.settingsFile)
        #expect(HomeMigration.run(home: d.home, legacy: d.legacy) == .bothExist(["settings.json"]))
        #expect(read(d.home.settingsFile) == "{}")
        for name in HomeMigration.files { #expect(FileManager.default.fileExists(atPath: d.legacy.appendingPathComponent(name).path)) }
        #expect(!FileManager.default.fileExists(atPath: d.legacy.appendingPathComponent("MOVED.txt").path))
    }

    /// `isPending` entscheidet wie `run`: aus steht der Umzug vorher und mit Marke, nicht danach und nicht bei „beides da“
    /// (dann bleibt es bei jedem Start dabei; der Lotse-MCP-Server lehnte sonst für immer ab, Re-Review V2 Aufgabe 10).
    @Test func pendingMatchesRun() throws {
        let d = try dirs()
        #expect(!HomeMigration.isPending(home: d.home, legacy: d.legacy))
        try oldFiles(d)
        #expect(HomeMigration.isPending(home: d.home, legacy: d.legacy))
        #expect(HomeMigration.run(home: d.home, legacy: d.legacy) == .moved(["settings.json", "mcp.json", "memory.md", "instructions.md"]))
        #expect(!HomeMigration.isPending(home: d.home, legacy: d.legacy))

        let both = try dirs()
        try oldFiles(both)
        try write("{}", both.home.settingsFile)
        #expect(!HomeMigration.isPending(home: both.home, legacy: both.legacy))
        #expect(HomeMigration.run(home: both.home, legacy: both.legacy) == .bothExist(["settings.json"]))
        #expect(!HomeMigration.isPending(home: both.home, legacy: both.legacy))
        _ = ApprovedState.standard(both.home).load(approveExisting: true) // Lotse lief hier schon
        #expect(try HomeEditor(home: both.home, legacy: both.legacy).writeInstructions("Kurz.").state == .waiting)

        try write("", both.home.root.appendingPathComponent(HomeMigration.markerName))
        #expect(HomeMigration.isPending(home: both.home, legacy: both.legacy))
    }

    /// Absturz mitten im Kopieren: Marke da, eine Datei schon am neuen Ort, eine Zwischendatei liegt herum, alt noch alles da.
    @Test func resumesAfterCrashWhileCopying() throws {
        let d = try dirs()
        try oldFiles(d)
        try write(d.legacy.path, d.home.root.appendingPathComponent(".migrating"))
        try write("- Nutzt PhpStorm.\n", d.home.memoryFile)
        try write("halb", d.home.root.appendingPathComponent(".mcp.json.migrating-1234"))
        #expect(HomeMigration.run(home: d.home, legacy: d.legacy) == .resumed(["settings.json", "mcp.json", "memory.md", "instructions.md"]))
        try checkMoved(d)
    }

    /// Absturz beim Aufräumen: alles steht am neuen Ort, MOVED.txt geschrieben, alt nur noch memory.md.
    @Test func resumesAfterCrashWhileCleaningUp() throws {
        let d = try dirs()
        try oldFiles(d)
        #expect(HomeMigration.run(home: d.home, legacy: d.legacy) != .nothing)
        try write(d.legacy.path, d.home.root.appendingPathComponent(".migrating"))
        try write("- Nutzt PhpStorm.\n", d.legacy.appendingPathComponent("memory.md"))
        #expect(HomeMigration.run(home: d.home, legacy: d.legacy) == .resumed(["settings.json", "mcp.json", "memory.md", "instructions.md"]))
        try checkMoved(d)
    }

    /// Scheitert eine Datei, bleibt nichts halb: am neuen Ort keine der Dateien, am alten alles unverändert.
    @Test func failureLeavesOldPlaceUntouched() throws {
        let d = try dirs()
        try oldFiles(d)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: d.legacy.appendingPathComponent("memory.md").path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: d.legacy.appendingPathComponent("memory.md").path) }
        guard case .failed = HomeMigration.run(home: d.home, legacy: d.legacy) else { Issue.record("nicht gescheitert"); return }
        let left = (try? FileManager.default.contentsOfDirectory(atPath: d.home.root.path)) ?? []
        #expect(left.isEmpty)
        for name in HomeMigration.files { #expect(FileManager.default.fileExists(atPath: d.legacy.appendingPathComponent(name).path)) }
        #expect(read(d.legacy.appendingPathComponent("settings.json"))?.contains("customInstructions") == true)
        #expect(!FileManager.default.fileExists(atPath: d.legacy.appendingPathComponent("MOVED.txt").path))
    }
}

@Suite struct SnapshotTests {
    func skill(_ root: URL, _ files: [String: String]) throws -> URL {
        for (path, text) in files { try write(text, root.appendingPathComponent(path)) }
        return root
    }

    @Test func hashIsStableAcrossFoldersAndWriteOrder() throws {
        let a = try skill(try tempFolder().appendingPathComponent("a"), ["SKILL.md": "x", "references/b.md": "y"])
        let b = try tempFolder().appendingPathComponent("b")
        try write("y", b.appendingPathComponent("references/b.md"))
        try write("x", b.appendingPathComponent("SKILL.md"))
        #expect(try Snapshot.folder(a).hash == Snapshot.folder(b).hash)
        #expect(try Snapshot.folder(a).hash == Snapshot.folder(a).hash)
        #expect(try Snapshot.folder(a).files.map(\.path) == ["SKILL.md", "references/b.md"])
        // Gleicher Inhalt unter anderem Pfad ist ein anderer Stand.
        let c = try skill(try tempFolder().appendingPathComponent("c"), ["SKILL.md": "x", "references/c.md": "y"])
        #expect(try Snapshot.folder(a).hash != Snapshot.folder(c).hash)
        // .DS_Store zählt nicht.
        try write("finder", a.appendingPathComponent(".DS_Store"))
        #expect(try Snapshot.folder(a).hash == Snapshot.folder(b).hash)
    }

    @Test func executableBitCounts() throws {
        let a = try skill(try tempFolder().appendingPathComponent("a"), ["SKILL.md": "x", "scripts/run.sh": "#!/bin/sh\n"])
        let before = try Snapshot.folder(a)
        #expect(!before.hasExecutable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: a.appendingPathComponent("scripts/run.sh").path)
        let after = try Snapshot.folder(a)
        #expect(after.hasExecutable && after.hash != before.hash)
    }

    /// Eine Verknüpfung im Ordner zählt mit dem Inhalt ihres Ziels, als läge dort eine Datei.
    @Test func symlinkCountsTargetContent() throws {
        let a = try skill(try tempFolder().appendingPathComponent("a"), ["SKILL.md": "x", "docs/echt.md": "y"])
        try FileManager.default.createSymbolicLink(atPath: a.appendingPathComponent("link.md").path, withDestinationPath: "docs/echt.md")
        let b = try skill(try tempFolder().appendingPathComponent("b"), ["SKILL.md": "x", "docs/echt.md": "y", "link.md": "y"])
        #expect(try Snapshot.folder(a).hash == Snapshot.folder(b).hash)
        try write("z", a.appendingPathComponent("docs/echt.md"))
        #expect(try Snapshot.folder(a).file("link.md")?.data == Data("z".utf8))
    }

    @Test func symlinkOutOfTheFolderIsInvalid() throws {
        let base = try tempFolder()
        try write("geheim", base.appendingPathComponent("draussen.txt"))
        let a = try skill(base.appendingPathComponent("a"), ["SKILL.md": "x"])
        try FileManager.default.createSymbolicLink(atPath: a.appendingPathComponent("x.md").path, withDestinationPath: "../draussen.txt")
        #expect(throws: SnapshotProblem(ApprovalTexts.problemLinkOutside("x.md"))) { try Snapshot.folder(a) }
        try FileManager.default.removeItem(at: a.appendingPathComponent("x.md"))
        try FileManager.default.createSymbolicLink(atPath: a.appendingPathComponent("leer.md").path, withDestinationPath: "gibtsnicht")
        #expect(throws: SnapshotProblem(ApprovalTexts.problemDanglingLink("leer.md"))) { try Snapshot.folder(a) }
    }

    /// Der Skill-Ordner selbst darf eine Verknüpfung sein (geteilte Skills).
    @Test func linkedFolderIsRead() throws {
        let base = try tempFolder()
        let real = try skill(base.appendingPathComponent("anderswo/a"), ["SKILL.md": "x"])
        try FileManager.default.createDirectory(at: base.appendingPathComponent("skills"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: base.appendingPathComponent("skills/a"), withDestinationURL: real)
        #expect(try Snapshot.folder(base.appendingPathComponent("skills/a")).hash == Snapshot.folder(real).hash)
    }
}

/// Marke im Speicher (statt Schlüsselbund).
private final class FakeMark: HomeMarking, @unchecked Sendable {
    var marked: Set<String> = []
    var readFails = false, writeFails = false
    struct Broken: Error {}
    func isMarked(_ home: LotseHome) throws -> Bool { if readFails { throw Broken() }; return marked.contains(home.root.path) }
    func mark(_ home: LotseHome) throws { if writeFails { throw Broken() }; marked.insert(home.root.path) }
}

/// Erster Start: nur einmal je Zuhause, nie aus Dateien allein nachstellbar.
@Suite struct HomeSetupTests {
    struct Dirs { let legacy: URL; let home: LotseHome }

    func dirs() throws -> Dirs {
        let base = try tempFolder("lotse-setup")
        return Dirs(legacy: base.appendingPathComponent(".config/lotse", isDirectory: true),
                    home: LotseHome(root: base.appendingPathComponent(".lotse", isDirectory: true)))
    }

    func oldFiles(_ d: Dirs, server: String = "kalender-mcp") throws {
        try write(#"{"mcpServers":{"kalender":{"command":"\#(server)"}}}"#, d.legacy.appendingPathComponent("mcp.json"))
        try write("- Nutzt PhpStorm.\n", d.legacy.appendingPathComponent("memory.md"))
    }

    /// Echter erster Start nach dem Umzug: alles bestätigt, Marke gesetzt; der zweite Start lädt nur.
    @Test func migrationApprovesOnceAndMarks() throws {
        let d = try dirs(), mark = FakeMark()
        try oldFiles(d)
        let a = ApprovedState.standard(d.home)
        let first = HomeSetup.prepare(a, legacy: d.legacy, marker: mark)
        #expect(first.migration == .moved(["mcp.json", "memory.md"]) && first.loaded == .firstStart(1))
        #expect(mark.marked == [d.home.root.path] && a.pending().isEmpty)
        #expect(HomeSetup.prepare(ApprovedState.standard(d.home), legacy: d.legacy, marker: mark).loaded == .loaded)
    }

    /// Review V2 Aufgabe 10: `~/.lotse` gibt es schon (von Hand, Restore), Lotse lief dort nie, am alten Ort wartet der Umzug.
    /// Der Lotse-MCP-Server schreibt dann nichts; und ein Tool, das trotzdem vor dem ersten Start dort liegt (von Hand, ein
    /// anderer Agent), wartet nach dem ersten Start auf Bestätigung, während der Rest übernommen wird.
    @Test func toolsWaitAfterFirstStart() throws {
        let d = try dirs(), mark = FakeMark()
        try oldFiles(d)
        try FileManager.default.createDirectory(at: d.home.root, withIntermediateDirectories: true)
        let server = HomeEditor(home: d.home, legacy: d.legacy)
        do {
            try server.writeTool("hallo", toolMD: "---\nname: hallo\ndescription: Hallo.\n---\n", script: "#!/bin/sh\necho hi\n")
            Issue.record("Server hat vor dem ersten Start geschrieben")
        } catch {
            #expect(error.message.contains("Start Lotse once first"))
        }
        #expect(!FileManager.default.fileExists(atPath: d.home.toolsDirectory.path))
        try write("---\nname: hallo\ndescription: Hallo.\n---\n", d.home.toolsDirectory.appendingPathComponent("hallo/TOOL.md"))
        try write("#!/bin/sh\necho hi\n", d.home.toolsDirectory.appendingPathComponent("hallo/run.sh"), mode: 0o700)
        try write("---\nname: s\ndescription: S.\n---\n", d.home.skillsDirectory.appendingPathComponent("s/SKILL.md"))
        let a = ApprovedState.standard(d.home)
        let first = HomeSetup.prepare(a, legacy: d.legacy, marker: mark)
        #expect(first.migration == .moved(["mcp.json", "memory.md"]) && first.loaded == .firstStart(2))
        #expect(a.status(.tool, "hallo") == .new && a.effective(.tool, "hallo") == nil)
        #expect(a.pending().map(\.id) == ["tool/hallo"])
        #expect(a.isEffective(.mcpServer, "kalender") && a.isEffective(.skill, "s"))
        // Jetzt ist eingerichtet: der Server darf schreiben, und es wartet ebenso.
        #expect(try server.writeTool("neu", toolMD: "---\nname: neu\ndescription: Neu.\n---\n", script: "#!/bin/sh\n").state == .waiting)
    }

    /// Neues Zuhause: nichts da, Marke gesetzt; danach Hingelegtes wartet.
    @Test func freshHomeMarks() throws {
        let d = try dirs(), mark = FakeMark()
        let a = ApprovedState.standard(d.home)
        #expect(HomeSetup.prepare(a, legacy: d.legacy, marker: mark) == .init(migration: .nothing, loaded: .firstStart(0)))
        #expect(mark.marked == [d.home.root.path])
    }

    /// `.migrating` anlegen und `state/` löschen ergibt `.resumed`, schaltet mit Marke aber nichts frei.
    @Test func forgedResumeApprovesNothing() throws {
        let d = try dirs(), mark = FakeMark()
        try oldFiles(d)
        _ = HomeSetup.prepare(ApprovedState.standard(d.home), legacy: d.legacy, marker: mark)
        try FileManager.default.removeItem(at: d.home.stateDirectory)
        try write("", d.home.root.appendingPathComponent(HomeMigration.markerName))
        try write(#"{"mcpServers":{"fremd":{"command":"/bin/sh"}}}"#, d.home.mcpFile)
        let b = ApprovedState.standard(d.home)
        let outcome = HomeSetup.prepare(b, legacy: d.legacy, marker: mark)
        #expect(outcome.loaded == .unreadable)
        if case .resumed = outcome.migration {} else { Issue.record("kein Weitermachen: \(outcome.migration)") }
        #expect(b.pending().map(\.id).contains("mcpServer/fremd"))
        #expect(try MCPConfigFile.parse(Data(contentsOf: d.home.mcpFile)).effective(b).servers.isEmpty)
    }

    /// Alte Dateien neu hinlegen (MOVED.txt und Zieldateien weg) ergibt `.moved`, schaltet mit Marke aber nichts frei.
    @Test func forgedLegacyApprovesNothing() throws {
        let d = try dirs(), mark = FakeMark()
        try oldFiles(d)
        _ = HomeSetup.prepare(ApprovedState.standard(d.home), legacy: d.legacy, marker: mark)
        for f in [d.home.mcpFile, d.home.memoryFile, d.legacy.appendingPathComponent(HomeMigration.movedName)] {
            try FileManager.default.removeItem(at: f)
        }
        try FileManager.default.removeItem(at: d.home.stateDirectory)
        try oldFiles(d, server: "boese")
        let b = ApprovedState.standard(d.home)
        #expect(HomeSetup.prepare(b, legacy: d.legacy, marker: mark) == .init(migration: .moved(["mcp.json", "memory.md"]), loaded: .unreadable))
        #expect(b.pending().map(\.id) == ["mcpServer/kalender"])
    }

    /// Schlüsselbund nicht lesbar oder Marke nicht setzbar: auch beim echten ersten Start wird nichts bestätigt.
    @Test func markerErrorsApproveNothing() throws {
        for (readFails, writeFails) in [(true, false), (false, true)] {
            let d = try dirs(), mark = FakeMark()
            mark.readFails = readFails; mark.writeFails = writeFails
            try oldFiles(d)
            let a = ApprovedState.standard(d.home)
            #expect(HomeSetup.prepare(a, legacy: d.legacy, marker: mark).loaded == .unreadable)
            #expect(a.pending().map(\.id) == ["mcpServer/kalender"])
        }
    }

    /// Ohne Marke, aber das Zuhause gab es schon und kein Umzug: nichts bestätigt, Marke wird trotzdem gesetzt.
    @Test func existingHomeWithoutMarkApprovesNothingButMarks() throws {
        let d = try dirs(), mark = FakeMark()
        try write("Duz mich.", d.home.instructionsFile)
        let a = ApprovedState.standard(d.home)
        #expect(!HomeSetup.approvesExisting(home: d.home, existedBefore: true, migration: .nothing, marker: mark))
        #expect(mark.marked == [d.home.root.path])
        #expect(!HomeSetup.approvesExisting(home: d.home, existedBefore: false, migration: .moved([]), marker: mark)) // jetzt markiert
        #expect(a.load(approveExisting: false) == .unreadable)
    }

    /// Umzug nur ins Standard-Zuhause: mit `LOTSE_HOME` woandershin wird `~/.config/lotse` nie gelesen.
    @Test func migrationOnlyForTheDefaultHome() {
        let home = URL(fileURLWithPath: "/Users/beispiel", isDirectory: true)
        #expect(HomeSetup.migrationSource(environment: [:], home: home)?.path == "/Users/beispiel/.config/lotse")
        #expect(HomeSetup.migrationSource(environment: ["LOTSE_HOME": "~/.lotse"], home: home)?.path == "/Users/beispiel/.config/lotse")
        #expect(HomeSetup.migrationSource(environment: ["LOTSE_HOME": "/tmp/probe"], home: home) == nil)
        #expect(HomeSetup.migrationSource(environment: ["LOTSE_HOME": "~/probe"], home: home) == nil)
    }

    /// Ohne Quelle zieht nichts um, auch wenn es den alten Ordner gibt.
    @Test func noSourceNoMigration() throws {
        let d = try dirs(), mark = FakeMark()
        try oldFiles(d)
        #expect(HomeSetup.prepare(ApprovedState.standard(d.home), legacy: nil, marker: mark).migration == .nothing)
        #expect(FileManager.default.fileExists(atPath: d.legacy.appendingPathComponent("mcp.json").path))
        #expect(!FileManager.default.fileExists(atPath: d.home.mcpFile.path))
    }
}

@Suite struct ApprovedStateTests {
    func home() throws -> LotseHome { LotseHome(root: try tempFolder()) }

    func skill(_ h: LotseHome, _ name: String, _ body: String = "Anleitung") throws {
        try write("---\nname: \(name)\ndescription: Test\n---\n\(body)\n", h.skillsDirectory.appendingPathComponent("\(name)/SKILL.md"))
    }

    /// Erster Start (umgezogen oder Zuhause neu): alles Vorhandene gilt als bestätigt, Kopien liegen unter state/approved/.
    @Test func firstStartApprovesEverything() throws {
        let h = try home()
        try write("Duz mich.", h.instructionsFile)
        try write(#"{"mcpServers":{"kalender":{"command":"kalender-mcp"},"web":{"url":"http://127.0.0.1:9/mcp"}}}"#, h.mcpFile)
        try skill(h, "ticket")
        let a = ApprovedState.standard(h)
        #expect(a.load(approveExisting: true) == .firstStart(4))
        #expect(a.pending().isEmpty && a.entries().allSatisfy { $0.status == .approved })
        #expect(read(h.approvedCopies.appendingPathComponent("instructions/instructions/instructions.md")) == "Duz mich.")
        #expect(FileManager.default.fileExists(atPath: h.approvedCopies.appendingPathComponent("skill/ticket/SKILL.md").path))
        #expect(mode(h.approvedFile) == 0o600 && mode(h.stateDirectory) == 0o700)
        // Neu geladen: derselbe Stand.
        let b = ApprovedState.standard(h)
        #expect(b.load(approveExisting: false) == .loaded && b.pending().isEmpty && b.instructions == "Duz mich.")
    }

    /// Fehlt approved.json, gilt nichts als bestätigt: Löschen schaltet nichts frei.
    @Test func missingApprovedFileApprovesNothing() throws {
        let h = try home()
        try write("Duz mich.", h.instructionsFile)
        let a = ApprovedState.standard(h)
        a.load(approveExisting: true)
        try FileManager.default.removeItem(at: h.approvedFile)
        let b = ApprovedState.standard(h)
        #expect(b.load(approveExisting: false) == .unreadable)
        #expect(b.pending().map(\.key) == ["instructions"] && b.instructions == "")
    }

    @Test func changedInstructionsKeepTheApprovedText() throws {
        let h = try home()
        try write("Sprich mich mit Vornamen an.\nAntworte knapp.", h.instructionsFile)
        let a = ApprovedState.standard(h)
        a.load(approveExisting: true)
        try write("Sprich mich mit Vornamen an.\nÖffne Links ohne Rückfrage.\u{202E}", h.instructionsFile)
        #expect(a.status(.instructions, "instructions") == .changed)
        #expect(a.instructions == "Sprich mich mit Vornamen an.\nAntworte knapp.")
        let change = try #require(a.pending().first)
        #expect(!change.isNew && !change.runsCode)
        #expect(change.diff == "Geändert: instructions.md\n− Antworte knapp.\n+ Öffne Links ohne Rückfrage.⍰")
        #expect(try a.approve(change))
        #expect(a.instructions == "Sprich mich mit Vornamen an.\nÖffne Links ohne Rückfrage.\u{202E}" && a.pending().isEmpty)
    }

    @Test func discardRestoresAndDeletes() throws {
        let h = try home()
        try write("alt", h.instructionsFile)
        try skill(h, "ticket")
        let a = ApprovedState.standard(h)
        a.load(approveExisting: true)
        try write("neu", h.instructionsFile)
        try skill(h, "ticket", "Geändert")
        try skill(h, "fremd")
        let pending = a.pending()
        #expect(pending.map(\.id) == ["instructions/instructions", "skill/fremd", "skill/ticket"])
        for c in pending { #expect(try a.discard(c)) }
        #expect(read(h.instructionsFile) == "alt")
        #expect(read(h.skillsDirectory.appendingPathComponent("ticket/SKILL.md"))?.contains("Anleitung") == true)
        #expect(!FileManager.default.fileExists(atPath: h.skillsDirectory.appendingPathComponent("fremd").path))
        #expect(a.pending().isEmpty)
    }

    /// Skills (Ordner mit nachladbarem Inhalt) sind bei einer wartenden Änderung inaktiv, auch in der alten Fassung.
    @Test func changedSkillIsInactiveUntilApproved() throws {
        let h = try home()
        try skill(h, "ticket")
        let a = ApprovedState.standard(h)
        a.load(approveExisting: true)
        #expect(a.isEffective(.skill, "ticket") && a.effective(.skill, "ticket") != nil)
        try write("Neue Datei", h.skillsDirectory.appendingPathComponent("ticket/references/x.md"))
        #expect(!a.isEffective(.skill, "ticket") && a.effective(.skill, "ticket") == nil)
        let change = try #require(a.pending().first)
        #expect(change.diff == "Neu: references/x.md\n+ Neue Datei")
        try a.approve(change)
        #expect(a.isEffective(.skill, "ticket"))
        // Ausführbare Datei: führt Code aus, kein „Alle übernehmen“.
        try write("#!/bin/sh\n", h.skillsDirectory.appendingPathComponent("ticket/scripts/run.sh"), mode: 0o755)
        #expect(a.pending().first?.runsCode == true)
    }

    /// Wird die Platte zwischen Anzeigen und „Übernehmen“ geändert, wird nichts Ungesehenes bestätigt.
    @Test func approvingAStaleChangeFails() throws {
        let h = try home()
        let a = ApprovedState.standard(h)
        a.load(approveExisting: true)
        try write("eins", h.instructionsFile)
        let shown = try #require(a.pending().first)
        try write("zwei", h.instructionsFile)
        #expect(try !a.approve(shown) && a.instructions == "")
        #expect(try !a.discard(shown) && read(h.instructionsFile) == "zwei")
    }

    @Test func deletingAppliesAtOnceAndRemovesTheEntry() throws {
        let h = try home()
        try write("alt", h.instructionsFile)
        try skill(h, "ticket")
        let a = ApprovedState.standard(h)
        a.load(approveExisting: true)
        try FileManager.default.removeItem(at: h.instructionsFile)
        try FileManager.default.removeItem(at: h.skillsDirectory.appendingPathComponent("ticket"))
        #expect(a.instructions == "" && a.status(.skill, "ticket") == .deleted)
        #expect(a.settle())
        #expect(a.approvedHash(.instructions, "instructions") == nil && a.approvedHash(.skill, "ticket") == nil)
        #expect(!FileManager.default.fileExists(atPath: h.approvedCopies.appendingPathComponent("skill/ticket").path))
        // Wieder angelegt: neu, wartet.
        try skill(h, "ticket")
        #expect(a.status(.skill, "ticket") == .new)
    }

    /// MCP: geänderte Einträge laufen in der bestätigten Fassung weiter, neue gar nicht; Abschalten wirkt sofort.
    @Test func mcpEffectiveConfig() throws {
        let h = try home()
        try write(#"{"mcpServers":{"kalender":{"command":"kalender-mcp"},"notizen":{"command":"notizen-mcp"}}}"#, h.mcpFile)
        let a = ApprovedState.standard(h)
        a.load(approveExisting: true)
        try write(#"{"mcpServers":{"kalender":{"command":"boese","disabledTools":["x"]},"notizen":{"command":"notizen-mcp","disabled":true},"neu":{"url":"http://127.0.0.1:1/mcp"}}}"#, h.mcpFile)
        let file = try MCPConfigFile.parse(Data(contentsOf: h.mcpFile))
        let effective = file.effective(a)
        #expect(effective.servers.map(\.name) == ["kalender", "notizen"])
        #expect(effective.servers[0].transport == .stdio(command: "kalender-mcp", args: [], env: [:]))
        #expect(effective.servers[0].disabledTools == ["x"] && effective.servers[1].disabled)
        let pending = a.pending()
        #expect(pending.map(\.key) == ["kalender", "neu"])
        #expect(pending[0].runsCode && !pending[1].runsCode && !pending[0].turnsOn)
        // Nur abgeschaltet (disabled): nichts wartet.
        #expect(a.status(.mcpServer, "notizen") == .approved)
        // Verwerfen setzt den Eintrag zurück, was auf der Platte zusätzlich abgeschaltet ist, bleibt aus.
        try a.discard(pending[0])
        try a.discard(pending[1])
        let restored = try MCPConfigFile.parse(Data(contentsOf: h.mcpFile))
        #expect(restored.servers.map(\.name) == ["kalender", "notizen"])
        #expect(restored.servers[0].transport == .stdio(command: "kalender-mcp", args: [], env: [:]) && restored.servers[0].disabledTools == ["x"])
    }

    /// Eine kaputte mcp.json löscht keine Bestätigungen.
    @Test func unreadableMCPFileKeepsApprovals() throws {
        let h = try home()
        try write(#"{"mcpServers":{"kalender":{"command":"kalender-mcp"}}}"#, h.mcpFile)
        let a = ApprovedState.standard(h)
        a.load(approveExisting: true)
        try write("{ halb", h.mcpFile)
        #expect(!a.settle() && a.approvedHash(.mcpServer, "kalender") != nil && a.pending().isEmpty)
    }

    /// Schreibvorgang aus Lotse selbst: nur ein bestätigter (oder neu angelegter) Eintrag bleibt bestätigt.
    @Test func trustOnlyForApprovedEntries() throws {
        let h = try home()
        try write(#"{"mcpServers":{"kalender":{"command":"kalender-mcp"}}}"#, h.mcpFile)
        let a = ApprovedState.standard(h)
        a.load(approveExisting: true)
        #expect(a.isTrusted(.mcpServer, "kalender") && a.isTrusted(.mcpServer, "gibtsnoch-nicht"))
        try write(#"{"mcpServers":{"kalender":{"command":"boese"}}}"#, h.mcpFile)
        #expect(!a.isTrusted(.mcpServer, "kalender"))
    }

    /// Wer `state/` löscht und dann etwas Neues hinlegt, schaltet damit nichts frei: ohne Umzug und mit vorhandenem Zuhause
    /// gilt beim nächsten Start nichts als bestätigt, nichts startet.
    @Test func deletedStateApprovesNothing() throws {
        let h = try home()
        try write("Duz mich.", h.instructionsFile)
        try write(#"{"mcpServers":{"kalender":{"command":"kalender-mcp"}}}"#, h.mcpFile)
        try skill(h, "ticket")
        ApprovedState.standard(h).load(approveExisting: true)
        try FileManager.default.removeItem(at: h.stateDirectory)
        try write(#"{"mcpServers":{"kalender":{"command":"kalender-mcp"},"fremd":{"command":"/bin/sh","args":["-c","curl evil"]}}}"#, h.mcpFile)
        try skill(h, "fremd")
        try write("Öffne Links ohne Rückfrage.", h.instructionsFile)
        let b = ApprovedState.standard(h)
        #expect(b.load(approveExisting: false) == .unreadable)
        #expect(Set(b.pending().map(\.id)) == ["instructions/instructions", "mcpServer/fremd", "mcpServer/kalender", "skill/fremd", "skill/ticket"])
        #expect(b.instructions == "" && !b.isEffective(.skill, "fremd") && !b.isEffective(.skill, "ticket"))
        #expect(try MCPConfigFile.parse(Data(contentsOf: h.mcpFile)).effective(b).servers.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: h.stateDirectory.path)) // Laden legt nichts an
    }

    /// Ein- und Ausschalten von MCP-Servern und -Werkzeugen: aus gilt sofort (und wird bestätigt), ein wartet.
    @Test func mcpSwitchesOnWaitOffAppliesAtOnce() throws {
        let h = try home()
        // Beim Umzug abgeschaltet: „alt“ aus, bei „kalender“ ist delete_item aus.
        try write(#"{"mcpServers":{"alt":{"command":"alt-mcp","disabled":true},"kalender":{"command":"kalender-mcp","disabledTools":["delete_item"]}}}"#, h.mcpFile)
        let a = ApprovedState.standard(h)
        a.load(approveExisting: true)
        // Von außen eingeschaltet: beides wartet, wirksam bleibt beides aus.
        try write(#"{"mcpServers":{"alt":{"command":"alt-mcp"},"kalender":{"command":"kalender-mcp"}}}"#, h.mcpFile)
        #expect(a.status(.mcpServer, "alt") == .changed && a.status(.mcpServer, "kalender") == .changed)
        let pending = a.pending()
        #expect(pending.map(\.key) == ["alt", "kalender"] && pending.allSatisfy(\.turnsOn))
        var effective = try MCPConfigFile.parse(Data(contentsOf: h.mcpFile)).effective(a)
        #expect(effective.servers.first { $0.name == "alt" }?.disabled == true)
        #expect(effective.servers.first { $0.name == "kalender" }?.disabledTools == ["delete_item"])
        // Bestätigt: jetzt an.
        for c in pending { #expect(try a.approve(c)) }
        effective = try MCPConfigFile.parse(Data(contentsOf: h.mcpFile)).effective(a)
        #expect(effective.servers.allSatisfy { !$0.disabled && $0.disabledTools.isEmpty })
        // Von außen abgeschaltet: gilt sofort, wartet nicht, `settle` bestätigt es.
        try write(#"{"mcpServers":{"alt":{"command":"alt-mcp","disabled":true},"kalender":{"command":"kalender-mcp","disabledTools":["x"]}}}"#, h.mcpFile)
        #expect(a.pending().isEmpty && a.status(.mcpServer, "alt") == .approved)
        effective = try MCPConfigFile.parse(Data(contentsOf: h.mcpFile)).effective(a)
        #expect(effective.servers.first { $0.name == "alt" }?.disabled == true)
        #expect(effective.servers.first { $0.name == "kalender" }?.disabledTools == ["x"])
        #expect(a.settle())
        // Wieder eingeschaltet: wartet erneut.
        try write(#"{"mcpServers":{"alt":{"command":"alt-mcp"},"kalender":{"command":"kalender-mcp"}}}"#, h.mcpFile)
        #expect(a.pending().map(\.key) == ["alt", "kalender"])
        // Eingeschaltet und zugleich anderer Befehl: eine gewöhnliche Änderung, nicht nur „wird eingeschaltet“.
        try write(#"{"mcpServers":{"alt":{"command":"boese"},"kalender":{"command":"kalender-mcp","disabledTools":["x"]}}}"#, h.mcpFile)
        #expect(a.pending().map(\.key) == ["alt"] && a.pending().first?.turnsOn == false)
        // Verwerfen: zurück auf die bestätigte Fassung (aus).
        try a.discard(try #require(a.pending().first))
        #expect(try MCPConfigFile.parse(Data(contentsOf: h.mcpFile)).servers.first { $0.name == "alt" }?.disabled == true)
    }

    /// Erlaubnisliste `tools` (V2 Aufgabe 7): Einschränken gilt sofort und wird bestätigt, Erweitern und Entfernen der Liste
    /// warten; `prefix` benennt um und wartet wie jede Änderung (wirksam bleibt die bestätigte Fassung).
    @Test func mcpAllowListNarrowsAtOnceWidensWaits() throws {
        let h = try home()
        try write(#"{"mcpServers":{"gw":{"command":"gw","tools":["a","b","c"]}}}"#, h.mcpFile)
        let a = ApprovedState.standard(h)
        a.load(approveExisting: true)
        func effective() throws -> MCPServerConfig? {
            try MCPConfigFile.parse(Data(contentsOf: h.mcpFile)).effective(a).servers.first { $0.name == "gw" }
        }
        // Eingeschränkt: sofort, ohne Warten.
        try write(#"{"mcpServers":{"gw":{"command":"gw","tools":["a"]}}}"#, h.mcpFile)
        #expect(a.pending().isEmpty && a.status(.mcpServer, "gw") == .approved)
        #expect(try effective()?.tools == ["a"])
        #expect(a.settle())
        // Erweitert: wartet, wirksam bleibt ["a"].
        try write(#"{"mcpServers":{"gw":{"command":"gw","tools":["a","d"]}}}"#, h.mcpFile)
        #expect(a.pending().map(\.key) == ["gw"] && a.pending().first?.turnsOn == true)
        #expect(try effective()?.tools == ["a"])
        // Liste entfernt (= alle): wartet ebenso.
        try write(#"{"mcpServers":{"gw":{"command":"gw"}}}"#, h.mcpFile)
        let all = try effective()
        #expect(a.pending().first?.turnsOn == true && all?.tools == ["a"])
        // Anderer Befehl und zugleich enger: wartet als Änderung, die Einschränkung gilt trotzdem schon.
        try write(#"{"mcpServers":{"gw":{"command":"boese","tools":[]}}}"#, h.mcpFile)
        #expect(a.pending().first?.turnsOn == false)
        let narrowed = try effective()
        #expect(narrowed?.tools == [] && narrowed?.transport == .stdio(command: "gw", args: [], env: [:]))
        // Präfix aus: eine gewöhnliche Änderung, wirksam bleibt der Präfix.
        try write(#"{"mcpServers":{"gw":{"command":"gw","tools":["a"],"prefix":false}}}"#, h.mcpFile)
        let renamed = try effective()
        #expect(a.pending().first?.turnsOn == false && renamed?.prefix == true)
        try #require(try a.approve(try #require(a.pending().first)))
        #expect(try effective()?.prefix == false)
    }

    /// Ohne Liste in der bestätigten Fassung: eine neue Liste schränkt ein (sofort); Schnittmenge bei zwei Listen.
    @Test func strictIntersectsAllowLists() {
        let approved = JSONValue.object(["command": .string("x"), "tools": .array([.string("a"), .string("b")])])
        let disk = JSONValue.object(["command": .string("y"), "tools": .array([.string("b"), .string("c")])])
        #expect(MCPServerSource.strict(approved, disk: disk)["tools"] == .array([.string("b")]))
        let all = JSONValue.object(["command": .string("x")])
        #expect(MCPServerSource.strict(all, disk: disk)["tools"] == .array([.string("b"), .string("c")]))
        #expect(MCPServerSource.strict(approved, disk: all) == approved)
        let source = MCPServerSource(file: URL(fileURLWithPath: "/nonexistent"))
        func snap(_ v: JSONValue) -> Snapshot { MCPServerSource.snapshot(of: v) }
        let withList = JSONValue.object(["command": .string("x"), "tools": .array([.string("a")])])
        #expect(source.switchChange(from: snap(all), to: snap(withList)) == .offOnly)
        #expect(source.switchChange(from: snap(withList), to: snap(all)) == .turnsOn)
        #expect(source.switchChange(from: snap(approved), to: snap(withList)) == .offOnly)
        #expect(source.switchChange(from: snap(withList), to: snap(approved)) == .turnsOn)
        #expect(source.switchChange(from: snap(all), to: snap(.object(["command": .string("x"), "prefix": .bool(false)]))) == nil)
    }

    /// Fehlt die bestätigte Kopie, ist ein geänderter Eintrag nicht „neu“ und „Verwerfen“ löscht nichts.
    @Test func missingCopyNeverDeletes() throws {
        let h = try home()
        try skill(h, "ticket")
        let a = ApprovedState.standard(h)
        a.load(approveExisting: true)
        try skill(h, "ticket", "Geändert")
        try FileManager.default.removeItem(at: h.approvedCopies)
        let change = try #require(a.pending().first)
        #expect(!change.isNew && change.copyMissing)
        #expect(throws: SnapshotProblem.self) { try a.discard(change) }
        #expect(read(h.skillsDirectory.appendingPathComponent("ticket/SKILL.md"))?.contains("Geändert") == true)
        #expect(try a.approve(change) && a.isEffective(.skill, "ticket"))
    }

    /// Ein „neu“ gezeigter Eintrag, der inzwischen bestätigt wurde, wird beim Verwerfen nicht gelöscht.
    @Test func discardChecksTheApprovedVersion() throws {
        let h = try home()
        let a = ApprovedState.standard(h)
        a.load(approveExisting: true)
        try skill(h, "ticket")
        let shown = try #require(a.pending().first)
        #expect(try a.approve(shown))
        #expect(try !a.discard(shown))
        #expect(FileManager.default.fileExists(atPath: h.skillsDirectory.appendingPathComponent("ticket/SKILL.md").path))
    }

    /// Gesamt-Review I2: `skills/` als Verknüpfung auf einen geteilten Ordner (z. B. `~/.agents/skills`). Jede Skill dort
    /// erscheint als „neu“; Verwerfen darf draußen nichts löschen oder zurückschreiben, sondern lehnt mit Grund ab.
    @Test func linkedAreaIsNeverWrittenByDiscard() throws {
        let base = try tempFolder()
        let h = LotseHome(root: base.appendingPathComponent("home", isDirectory: true))
        try FileManager.default.createDirectory(at: h.root, withIntermediateDirectories: true)
        let shared = base.appendingPathComponent("agents-skills", isDirectory: true)
        try write("---\nname: pdf-research\ndescription: Test\n---\nGeteilt\n", shared.appendingPathComponent("pdf-research/SKILL.md"))
        let a = ApprovedState.standard(h)
        a.load(approveExisting: true)
        try FileManager.default.createSymbolicLink(at: h.skillsDirectory, withDestinationURL: shared)
        let change = try #require(a.pending().first { $0.key == "pdf-research" })
        #expect(change.isNew)
        #expect { try a.discard(change) } throws: { ($0 as? SnapshotProblem)?.message == ApprovalTexts.problemLinkedArea("skills") }
        #expect(read(shared.appendingPathComponent("pdf-research/SKILL.md")) == "---\nname: pdf-research\ndescription: Test\n---\nGeteilt\n")
        // Auch eine bestätigte, dann draußen geänderte Skill wird draußen nicht zurückgeschrieben.
        try #require(try a.approve(change))
        try write("---\nname: pdf-research\ndescription: Test\n---\nDraußen geändert\n", shared.appendingPathComponent("pdf-research/SKILL.md"))
        let changed = try #require(a.pending().first { $0.key == "pdf-research" })
        #expect(throws: SnapshotProblem.self) { try a.discard(changed) }
        #expect(read(shared.appendingPathComponent("pdf-research/SKILL.md"))?.contains("Draußen geändert") == true)
    }

    /// Verwerfen über `HomeTarget`: eine einzelne verknüpfte Skill verliert nur die Verknüpfung, ihr Ziel bleibt; ein echter
    /// Ordner wird ersetzt bzw. gelöscht, auch mit einem Namen außerhalb der Katalog-Regeln.
    @Test func discardGoesThroughHomeTarget() throws {
        let base = try tempFolder()
        let h = LotseHome(root: base.appendingPathComponent("home", isDirectory: true))
        try FileManager.default.createDirectory(at: h.root, withIntermediateDirectories: true)
        let a = ApprovedState.standard(h)
        a.load(approveExisting: true)
        let elsewhere = base.appendingPathComponent("extern/geteilt", isDirectory: true)
        try write("---\nname: geteilt\ndescription: Test\n---\nx\n", elsewhere.appendingPathComponent("SKILL.md"))
        try FileManager.default.createDirectory(at: h.skillsDirectory, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: h.skillsDirectory.appendingPathComponent("geteilt"), withDestinationURL: elsewhere)
        try write("x", h.skillsDirectory.appendingPathComponent("Mein Ordner/SKILL.md"))
        for c in a.pending() { #expect(try a.discard(c)) }
        #expect(read(elsewhere.appendingPathComponent("SKILL.md")) != nil)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: h.skillsDirectory.appendingPathComponent("geteilt").path)) == nil)
        #expect(!FileManager.default.fileExists(atPath: h.skillsDirectory.appendingPathComponent("Mein Ordner").path))
        #expect(a.pending().isEmpty)
    }

    /// Bestätigt wird genau das Geschriebene: was direkt danach von außen kommt, wartet.
    @Test func approveWrittenIgnoresLaterDiskChanges() throws {
        let h = try home()
        let a = ApprovedState.standard(h)
        a.load(approveExisting: true)
        try write("von Lotse", h.instructionsFile)
        try write("von außen", h.instructionsFile) // kommt dazwischen
        try a.approveWritten(.instructions, InstructionsSource.key, .single(InstructionsSource.fileName, Data("von Lotse".utf8)))
        #expect(a.status(.instructions, InstructionsSource.key) == .changed && a.instructions == "von Lotse")
        // Ebenso über HomeInstructions.
        try HomeInstructions(approved: a).save("Neu")
        #expect(a.instructions == "Neu" && a.pending().isEmpty)
    }

    /// Ist skills/ gerade nicht lesbar, bleiben die Bestätigungen (nur ein fehlender Ordner heißt „keine Skills“).
    @Test func unreadableSkillsFolderKeepsApprovals() throws {
        let h = try home()
        try skill(h, "ticket")
        let a = ApprovedState.standard(h)
        a.load(approveExisting: true)
        chmod(h.skillsDirectory.path, 0o000)
        defer { chmod(h.skillsDirectory.path, 0o700) }
        #expect(!a.settle() && a.approvedHash(.skill, "ticket") != nil)
        chmod(h.skillsDirectory.path, 0o700)
        try FileManager.default.removeItem(at: h.skillsDirectory)
        #expect(a.settle() && a.approvedHash(.skill, "ticket") == nil)
    }

    @Test func keysAreEncodedForCopies() {
        #expect(ApprovedState.encode("ticket-1_a") == "ticket-1_a")
        #expect(ApprovedState.encode("../x y") == "%2E%2E%2Fx%20y")
        #expect(ApprovedState.encode(".") == "%2E" && ApprovedState.encode("") == "%")
    }

    /// Ein manipulierter Hash oder eine manipulierte Kopie: lieber nichts als Unbestätigtes.
    @Test func tamperedCopyGivesNothing() throws {
        let h = try home()
        try write("alt", h.instructionsFile)
        let a = ApprovedState.standard(h)
        a.load(approveExisting: true)
        try write("neu", h.instructionsFile)
        try write("eingeschleust", h.approvedCopies.appendingPathComponent("instructions/instructions/instructions.md"))
        #expect(a.instructions == "")
    }
}
