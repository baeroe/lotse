import Foundation
import Testing
@testable import LotseCore

/// Fix-Runde 2 von V2 Aufgabe 11: Wer `tools/`, `skills/` oder `packs/` zwischen Prüfen und Handeln gegen eine Verknüpfung nach
/// draußen tauscht, erreicht dort nichts. Der Tausch passiert über `HomeTarget.afterCheck` an einer gewählten Prüfung, draußen
/// liegt eine Kopie mit gleichem Inhalt (gleiche Hashes), damit jeder Zugriff, der der Verknüpfung folgte, etwas träfe.
@Suite final class HomeTargetRaceTests {
    let root: URL

    init() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-race-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        root = URL(fileURLWithPath: SkillCatalog.canonical(tmp.path)!, isDirectory: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    /// Ein Zuhause mit installiertem Demo-Paket und daneben `outside/<bereich>` als Kopie, `<bereich>_alt` zeigt dorthin.
    struct Scene {
        let home: LotseHome
        let outside: URL
        let repo: TestRepo
        var manager: PackManager { PackManager(home: home, git: PackGit(timeout: .seconds(30))) }

        /// Alle Pfade unter `outside` mit Inhalt bzw. Verknüpfungsziel.
        func fingerprint() -> [String: String] {
            var out: [String: String] = [:]
            let walk = FileManager.default.enumerator(atPath: outside.path)
            while let item = walk?.nextObject() as? String {
                let path = outside.path + "/" + item
                if let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: path) {
                    out[item] = "-> " + dest
                } else if let data = FileManager.default.contents(atPath: path) {
                    out[item] = String(decoding: data, as: UTF8.self)
                } else {
                    out[item] = "dir"
                }
            }
            return out
        }

        /// `<bereich>` ↔ `<bereich>_alt` in einem Schritt tauschen: danach ist `<bereich>` die Verknüpfung nach draußen.
        func swap(_ area: HomeTarget.Area) {
            let real = home.root.appendingPathComponent(area.rawValue).path
            let alt = home.root.appendingPathComponent(area.rawValue + "_alt").path
            #expect(renamex_np(real, alt, UInt32(RENAME_SWAP)) == 0)
        }
    }

    func scene(_ label: String) throws -> Scene {
        let base = root.appendingPathComponent(label, isDirectory: true)
        let home = LotseHome(root: base.appendingPathComponent("home", isDirectory: true))
        try FileManager.default.createDirectory(at: home.root, withIntermediateDirectories: true)
        ApprovedState.standard(home).load(approveExisting: true)
        let repo = try TestRepo(in: base.appendingPathComponent("repos", isDirectory: true))
        try repo.standardPack()
        try repo.commit()
        _ = try PackManager(home: home, git: PackGit(timeout: .seconds(30))).install(repo.url)
        let outside = base.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        for area in ["tools", "skills", "packs"] {
            let copy = outside.appendingPathComponent(area)
            try FileManager.default.copyItem(at: home.root.appendingPathComponent(area), to: copy)
            try Data("keep me\n".utf8).write(to: copy.appendingPathComponent("sentinel.txt"))
            try FileManager.default.createSymbolicLink(atPath: home.root.appendingPathComponent(area + "_alt").path, withDestinationPath: copy.path)
        }
        return Scene(home: home, outside: outside, repo: repo)
    }

    /// Tauscht `area` bei der `at`-ten Prüfung dieses Bereichs (einmal).
    final class Trigger: @unchecked Sendable {
        let scene: Scene, area: HomeTarget.Area, at: Int
        private var count = 0
        private(set) var fired = false
        init(_ scene: Scene, _ area: HomeTarget.Area, at: Int) { self.scene = scene; self.area = area; self.at = at }
        func check(_ checked: HomeTarget.Area) {
            guard checked == area, !fired else { return }
            count += 1
            if count == at { scene.swap(area); fired = true }
        }
    }

    func race(_ s: Scene, _ area: HomeTarget.Area, at: Int, _ body: () throws -> Void) -> Bool {
        let trigger = Trigger(s, area, at: at)
        HomeTarget.$afterCheck.withValue({ trigger.check($0) }) { _ = try? body() }
        return trigger.fired
    }

    @Test func uninstallNeverReachesOutside() throws {
        for area in [HomeTarget.Area.tools, .skills, .packs] {
            for at in 1...4 {
                let s = try scene("uninstall-\(area.rawValue)-\(at)")
                let before = s.fingerprint()
                let fired = race(s, area, at: at) { _ = try s.manager.uninstall("demo") }
                #expect(s.fingerprint() == before, "\(area) at \(at)")
                if at == 1 { #expect(fired, "\(area)") }
            }
        }
    }

    @Test func updateNeverReachesOutside() throws {
        for area in [HomeTarget.Area.tools, .skills, .packs] {
            for at in 1...4 {
                let s = try scene("update-\(area.rawValue)-\(at)")
                try s.repo.write("tools/wuerfeln/run.sh", "#!/bin/sh\necho 6\n", executable: true)
                try s.repo.write("skills/ticket/SKILL.md", TestRepo.skillMD("ticket", description: "Writes better tickets."))
                try s.repo.commit()
                let before = s.fingerprint()
                let fired = race(s, area, at: at) { _ = try s.manager.update("demo") }
                #expect(s.fingerprint() == before, "\(area) at \(at)")
                if at == 1 { #expect(fired, "\(area)") }
            }
        }
    }

    @Test func sweepNeverReachesOutside() throws {
        let s = try scene("sweep")
        for dir in [s.home.root.appendingPathComponent("packs"), s.outside.appendingPathComponent("packs")] {
            let old = dir.appendingPathComponent(".incoming-old", isDirectory: true)
            try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: old.appendingPathComponent("f"))
        }
        let before = s.fingerprint()
        #expect(race(s, .packs, at: 1) { HomeTarget.sweepPacks(home: s.home) })
        #expect(s.fingerprint() == before)
    }

    /// Jede Operation, nachdem der Bereich schon geprüft ist und dann getauscht wird.
    @Test func operationsAfterTheCheckFail() throws {
        let s = try scene("direct")
        let before = s.fingerprint()
        let tool = try HomeTarget.resolve(.tools, "wuerfeln", home: s.home)
        let fresh = try HomeTarget.resolve(.tools, "neu", home: s.home)
        let checkout = try HomeTarget.resolve(.packs, "demo", home: s.home)
        s.swap(.tools)
        s.swap(.packs)
        #expect(throws: HomeEditor.Failure.self) { try tool.remove() }
        #expect(throws: HomeEditor.Failure.self) { try tool.replace(with: [SnapshotFile(path: "TOOL.md", data: Data("x".utf8))]) }
        #expect(throws: HomeEditor.Failure.self) { try fresh.replace(with: [SnapshotFile(path: "TOOL.md", data: Data("x".utf8))]) }
        #expect(throws: SafeFS.Failure.self) { try fresh.link(to: "/tmp") }
        #expect(throws: HomeEditor.Failure.self) { try checkout.remove() }
        let incoming = s.home.root.appendingPathComponent("packs_alt/.incoming-x", isDirectory: true)
        try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
        #expect(throws: HomeEditor.Failure.self) { try checkout.place(incoming) }
        #expect(s.fingerprint() == before)
    }

    @Test func homeEditorNeverReachesOutside() throws {
        let s = try scene("editor")
        let editor = HomeEditor(home: s.home)
        let before = s.fingerprint()
        let tool = "---\nname: wuerfeln\ndescription: Rolls.\nconfirm: ask\n---\n"
        #expect(race(s, .tools, at: 1) { try editor.writeTool("wuerfeln", toolMD: tool, script: "#!/bin/sh\necho 1\n") })
        #expect(s.fingerprint() == before)
        s.swap(.tools) // zurück
        #expect(race(s, .tools, at: 1) { try editor.deleteTool("wuerfeln") })
        #expect(s.fingerprint() == before)
        #expect(race(s, .skills, at: 1) { try editor.writeSkill("ticket", skillMD: TestRepo.skillMD("ticket")) })
        #expect(s.fingerprint() == before)
        s.swap(.skills)
        #expect(race(s, .skills, at: 1) { try editor.deleteSkill("ticket") })
        #expect(s.fingerprint() == before)
        // Ohne Tausch arbeitet der Editor wie gewohnt.
        s.swap(.skills)
        try editor.deleteSkill("ticket")
        #expect(!FileManager.default.fileExists(atPath: s.home.skillsDirectory.appendingPathComponent("ticket").path))
    }

    /// Scheitert ein Teil (hier ist skills/ eine Verknüpfung), werden die anderen trotzdem entfernt, und der Bericht sagt genau,
    /// was weg ist und was nicht (kein „Nothing was written“ nach einem Löschen).
    @Test func partialUninstallSaysWhatHappened() throws {
        let s = try scene("partial")
        let before = s.fingerprint()
        s.swap(.skills)
        let report = try s.manager.uninstall("demo")
        #expect(report.parts.first { $0.name == "wuerfeln" }?.action == .removed)
        #expect(report.parts.first { $0.name == "demo" }?.action == .removed)
        guard case .kept(let why) = report.parts.first(where: { $0.name == "ticket" })?.action else {
            Issue.record("\(report.parts)")
            return
        }
        #expect(why.contains("symbolic link") && !why.contains("Nothing was written"), "\(why)")
        #expect(report.warnings.contains { $0.message.contains("skill ticket") })
        // Im Reiter lokalisiert (Gesamt-Review, V2-11): Bezeichnung und Systemfehler in der Oberflächensprache.
        let shown = try #require(report.warnings.first { $0.message.contains("skill ticket") }).localized
        #expect(shown.hasPrefix("Skill ticket: ") && !shown.contains("symbolic link") && !shown.contains("skill ticket"), "\(shown)")
        #expect(report.warnings.allSatisfy { !$0.message.contains("Nothing was") })
        #expect(try PackLock.read(s.home).packs.isEmpty)
        #expect(s.fingerprint() == before)
    }

    /// Systemfehler: englisch für CLI/MCP, in der Oberflächensprache für Reiter und Fenster.
    @Test func systemErrorsAreLocalized() {
        let loop = SafeFS.Failure(code: ELOOP)
        #expect(loop.text == "Too many levels of symbolic links" && loop.localizedText == "Auf dem Weg liegt eine Verknüpfung")
        #expect(SafeFS.Failure(code: EIO).localizedText == "Systemfehler 5")
        let f = HomeEditor.Failure.text("Der Ordner konnte nicht eingesetzt werden: %@. Nichts wurde geändert.",
                                        english: [loop.text], localized: [loop.localizedText])
        #expect(f.message.contains("symbolic links") && f.localized.contains("Verknüpfung"))
    }

    /// Löschen eines Baums folgt keiner Verknüpfung darin, auch nicht in tieferen Ebenen.
    @Test func removeTreeKeepsLinkTargets() throws {
        let s = try scene("tree")
        let before = s.fingerprint()
        let tree = s.home.root.appendingPathComponent("packs/.x.deleted-1", isDirectory: true)
        try FileManager.default.createDirectory(at: tree.appendingPathComponent("a/b"), withIntermediateDirectories: true)
        try Data("y".utf8).write(to: tree.appendingPathComponent("a/b/file"))
        try FileManager.default.createSymbolicLink(atPath: tree.appendingPathComponent("a/out").path, withDestinationPath: s.outside.path)
        try FileManager.default.createSymbolicLink(atPath: tree.appendingPathComponent("a/b/tools").path,
                                                   withDestinationPath: s.outside.appendingPathComponent("tools").path)
        try SafeFS.removeTree(tree.path)
        #expect(!FileManager.default.fileExists(atPath: tree.path))
        #expect(s.fingerprint() == before)
        // Ein Pfad mit Verknüpfung auf dem Weg wird abgelehnt.
        #expect(throws: SafeFS.Failure.self) { try SafeFS.removeTree(s.home.root.appendingPathComponent("tools_alt/sentinel.txt").path) }
        #expect(s.fingerprint() == before)
    }
}
