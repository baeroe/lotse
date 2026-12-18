import Foundation
import LotseCore
import Testing
@testable import LotseMac

/// Reiter „Skills“: Zeilen aus dem Ordner, Schalter schreiben `Settings.skills` und gelten sofort.
@Suite struct SkillsViewModelTests {
    struct Rig {
        let model: SkillsViewModel
        let settings: SettingsViewModel
        let rules: ApprovalRules
        let root: URL
        let file: URL
    }

    func make(skills: [String] = []) async throws -> Rig {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-skills-tab-\(UUID().uuidString)", isDirectory: true)
        let root = dir.appendingPathComponent("skills", isDirectory: true)
        func skill(_ folder: String, name: String? = nil, description: String, in parent: URL = root) throws {
            let d = parent.appendingPathComponent(folder, isDirectory: true)
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            try Data("---\nname: \(name ?? folder)\ndescription: \(description)\n---\nText\n".utf8).write(to: d.appendingPathComponent("SKILL.md"))
        }
        try skill("ticket", description: "Schreibt Tickets.")
        try skill("lang", description: String(repeating: "Wort ", count: 60))
        try skill("kaputt", name: "anders", description: "x")
        try skill("verlinkt", description: "Liegt woanders.", in: dir.appendingPathComponent("extern", isDirectory: true))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("verlinkt"),
                                                   withDestinationURL: dir.appendingPathComponent("extern/verlinkt"))
        let file = dir.appendingPathComponent("settings.json")
        var initial = Settings()
        initial.skills = skills
        let store = SettingsStore(fileURL: file)
        try await store.save(initial)
        let rules = ApprovalRules(initial)
        let settings = SettingsViewModel(store: store, llm: StubLLM(models: []), rules: rules)
        let model = SkillsViewModel(catalog: SkillCatalog(root: root), settings: settings)
        await model.reload()
        return Rig(model: model, settings: settings, rules: rules, root: root, file: file)
    }

    @Test func rowsShowEverySkillWithState() async throws {
        let r = try await make(skills: ["ticket", "geloescht"])
        let rows = r.model.rows
        #expect(rows.map(\.name) == ["kaputt", "lang", "ticket", "verlinkt", "geloescht"])
        let ticket = try #require(rows.first { $0.name == "ticket" })
        #expect(ticket.enabled && ticket.isValid && ticket.summary == "Schreibt Tickets." && ticket.link == nil)
        #expect(ticket.detail.hasPrefix("Schreibt Tickets.\n\n") && ticket.detail.hasSuffix("/skills/ticket"))
        let broken = try #require(rows.first { $0.name == "kaputt" })
        #expect(!broken.isValid && !broken.canToggle && broken.summary == "name „anders“ passt nicht zum Ordnernamen")
        let long = try #require(rows.first { $0.name == "lang" })
        #expect(long.summary.count == SkillsViewModel.summaryLimit && long.summary.hasSuffix("…"))
        #expect(rows.first { $0.name == "verlinkt" }?.link?.hasSuffix("/extern/verlinkt") == true)
        let gone = try #require(rows.last)
        #expect(gone.problem == "Nicht gefunden" && gone.enabled && gone.canToggle)
        #expect(r.model.enabledCount == 1)
    }

    @Test func toggleSavesAndAppliesAtOnce() async throws {
        let r = try await make()
        let row = try #require(r.model.rows.first { $0.name == "ticket" })
        await r.model.setEnabled(true, for: row)
        #expect(r.rules.effective.skills == ["ticket"] && r.rules.pending == nil)
        let saved = try Settings.decode(Data(contentsOf: r.file))
        #expect(saved.skills == ["ticket"])
        #expect(r.model.rows.first { $0.name == "ticket" }?.enabled == true)
        await r.model.setEnabled(false, for: row)
        #expect(r.rules.effective.skills.isEmpty)
    }

    @Test func invalidCannotBeSwitchedOnButMissingCanBeSwitchedOff() async throws {
        let r = try await make(skills: ["geloescht"])
        await r.model.setEnabled(true, for: try #require(r.model.rows.first { $0.name == "kaputt" }))
        #expect(r.rules.effective.skills == ["geloescht"])
        await r.model.setEnabled(false, for: try #require(r.model.rows.first { $0.name == "geloescht" }))
        #expect(r.rules.effective.skills.isEmpty && r.model.rows.count == 4)
    }

    @Test func reloadPicksUpNewFolders() async throws {
        let r = try await make()
        let d = r.root.appendingPathComponent("neu")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try Data("---\nname: neu\ndescription: Neu.\n---\n".utf8).write(to: d.appendingPathComponent("SKILL.md"))
        #expect(!r.model.rows.contains { $0.name == "neu" })
        await r.model.reload()
        #expect(r.model.rows.contains { $0.name == "neu" })
    }

    @Test func rootIsShownWithTilde() {
        #expect(SkillsViewModel.abbreviated(FileManager.default.homeDirectoryForCurrentUser.path + "/.lotse/skills") == "~/.lotse/skills")
        #expect(SkillsViewModel.abbreviated("/tmp/x") == "/tmp/x")
    }
}
