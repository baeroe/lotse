import Foundation
import Testing
@testable import LotseCore

/// `Lotse skills list|get`: gibt die mitgelieferten Agent Skills aus, nur Dateien im Skill-Ordner.
@Suite struct SkillsCommandTests {
    /// Ordner mit zwei Skills wie im Repo (`lotse-setup`, `lotse-extend` samt `references/`) und einer Datei daneben.
    func makeRoot() throws -> URL {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("skills-cmd-\(UUID().uuidString)", isDirectory: true)
        let root = base.appendingPathComponent("skills", isDirectory: true)
        let fm = FileManager.default
        for (name, description) in [("lotse-setup", "Use when setting up Lotse."), ("lotse-extend", "Use when extending Lotse.")] {
            try fm.createDirectory(at: root.appendingPathComponent("\(name)/references"), withIntermediateDirectories: true)
            try Data("---\nname: \(name)\ndescription: \(description)\n---\n# \(name)\n".utf8)
                .write(to: root.appendingPathComponent("\(name)/SKILL.md"))
        }
        try Data("# Tools\n".utf8).write(to: root.appendingPathComponent("lotse-extend/references/tools.md"))
        try Data("secret".utf8).write(to: base.appendingPathComponent("outside.txt"))
        return root
    }

    @Test func listShowsShortNamesAndDescriptions() throws {
        let out = SkillsCommand.run(["list"], root: try makeRoot())
        #expect(out.code == 0)
        #expect(out.stdout.contains("setup (lotse-setup)\n  Use when setting up Lotse."))
        #expect(out.stdout.contains("extend (lotse-extend)\n  Use when extending Lotse."))
    }

    @Test func getPrintsSkillUnchangedAndListsFilesOnStderr() throws {
        let root = try makeRoot()
        let out = SkillsCommand.run(["get", "extend"], root: root)
        #expect(out.code == 0)
        #expect(out.stdout == "---\nname: lotse-extend\ndescription: Use when extending Lotse.\n---\n# lotse-extend\n")
        #expect(out.stderr.contains("references/tools.md"))
        #expect(SkillsCommand.run(["get", "lotse-setup"], root: root).stdout.hasPrefix("---\nname: lotse-setup"))
    }

    @Test func getFile() throws {
        let out = SkillsCommand.run(["get", "extend", "--file", "references/tools.md"], root: try makeRoot())
        #expect(out.code == 0 && out.stdout == "# Tools\n" && out.stderr.isEmpty)
    }

    @Test func unknownSkillNamesTheAvailableOnes() throws {
        let out = SkillsCommand.run(["get", "voice"], root: try makeRoot())
        #expect(out.code == 1)
        #expect(out.stderr.contains("Unknown skill \"voice\""))
        #expect(out.stderr.contains("setup (lotse-setup)") && out.stderr.contains("extend (lotse-extend)"))
    }

    @Test func fileOutsideTheSkillIsRefused() throws {
        let root = try makeRoot()
        for path in ["../../outside.txt", "references/../../lotse-setup/SKILL.md", "/etc/hosts", "~/x"] {
            let out = SkillsCommand.run(["get", "extend", "--file", path], root: root)
            #expect(out.code == 1, "\(path)")
            #expect(out.stdout.isEmpty)
        }
        // Eine Verknüpfung im Skill, die hinaus zeigt, liest der Befehl nicht.
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("lotse-extend/references/link.md").path,
                                                   withDestinationPath: root.deletingLastPathComponent().appendingPathComponent("outside.txt").path)
        let linked = SkillsCommand.run(["get", "extend", "--file", "references/link.md"], root: root)
        #expect(linked.code == 1 && linked.stderr.contains("outside the skill"))
    }

    @Test func missingFileAndUsage() throws {
        let root = try makeRoot()
        #expect(SkillsCommand.run(["get", "extend", "--file", "references/nope.md"], root: root).code == 1)
        #expect(SkillsCommand.run([], root: root).code == 2)
        #expect(SkillsCommand.run(["frobnicate"], root: root).code == 2)
        #expect(SkillsCommand.run(["get"], root: root).code == 2)
        #expect(SkillsCommand.run(["list", "x"], root: root).code == 2)
        #expect(SkillsCommand.run(["--help"], root: root).code == 0)
    }

    @Test func noBundledSkills() {
        let out = SkillsCommand.run(["list"], root: nil)
        #expect(out.code == 1 && out.stderr.contains("no bundled agent skills"))
    }

    @Test func bundledRootPrefersResourcesThenSourceTree() throws {
        let root = try makeRoot()
        let base = root.deletingLastPathComponent()
        // App: Contents/Resources/skills.
        #expect(SkillsCommand.bundledRoot(resources: base, executable: URL(fileURLWithPath: "/nowhere/Lotse"))?.standardizedFileURL
                == root.standardizedFileURL)
        // swift build: .build/<triple>/debug/Lotse unter einem Ordner mit Package.swift und skills/.
        try Data().write(to: base.appendingPathComponent("Package.swift"))
        let bin = base.appendingPathComponent(".build/arm64-apple-macosx/debug", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let found = SkillsCommand.bundledRoot(resources: bin, executable: bin.appendingPathComponent("Lotse"))
        #expect(found?.resolvingSymlinksInPath() == root.resolvingSymlinksInPath())
        #expect(SkillsCommand.bundledRoot(resources: nil, executable: URL(fileURLWithPath: "/nowhere/bin/Lotse")) == nil)
    }
}
