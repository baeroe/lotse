import Foundation
import LotseCore
import Testing
@testable import LotseMac

/// Reiter „Tools“: Zeilen aus dem Ordner mit Status, Argumenten und Kollision; Schalter schreiben `Settings.disabledTools`.
@Suite struct ToolsViewModelTests {
    struct Rig {
        let model: ToolsViewModel
        let rules: ApprovalRules
        let home: LotseHome
        let file: URL
        let revealed: Revealed
    }

    final class Revealed: @unchecked Sendable { var urls: [URL] = [] }

    static func tool(_ name: String, in root: URL, head: String = "", executable: Bool = true) throws {
        let d = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try Data("---\nname: \(name)\ndescription: Tool \(name).\n\(head)---\nText\n".utf8).write(to: d.appendingPathComponent("TOOL.md"))
        let script = d.appendingPathComponent("run.sh")
        try Data("#!/bin/sh\necho ok\n".utf8).write(to: script)
        chmod(script.path, executable ? 0o755 : 0o644)
    }

    func make(disabled: [String] = [], approve: Bool = true, reserved: Set<String> = []) async throws -> Rig {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-tools-tab-\(UUID().uuidString)", isDirectory: true)
        let home = LotseHome(root: dir.appendingPathComponent("home", isDirectory: true))
        let root = home.toolsDirectory
        try Self.tool("wetter", in: root, head: """
            args:
              ort: {type: string, description: Stadt, required: true}
              tage: {type: integer, default: 1, minimum: 1, maximum: 3}
              einheit: {type: enum, values: [celsius, fahrenheit], default: celsius}
            confirm: never
            readonly: true

            """)
        try Self.tool("open", in: root, head: "confirm: announce\n")
        try Self.tool("kaputt", in: root, executable: false)
        let approved = ApprovedState.standard(home)
        approved.load(approveExisting: approve)
        let file = dir.appendingPathComponent("settings.json")
        var initial = Settings()
        initial.disabledTools = disabled
        let store = SettingsStore(fileURL: file)
        try await store.save(initial)
        let rules = ApprovalRules(initial)
        let settings = SettingsViewModel(store: store, llm: StubLLM(models: []), rules: rules)
        let revealed = Revealed()
        let model = ToolsViewModel(catalog: ToolCatalog(root: root), settings: settings, approved: approved, reserved: { reserved },
                                   reveal: { revealed.urls.append($0) })
        await model.reload()
        return Rig(model: model, rules: rules, home: home, file: file, revealed: revealed)
    }

    @Test func rowsShowStatusArgumentsAndBehavior() async throws {
        let r = try await make(reserved: ["open", "screenshot"])
        let rows = r.model.rows
        #expect(rows.map(\.name) == ["kaputt", "open", "wetter"])
        let wetter = try #require(rows.first { $0.name == "wetter" })
        #expect(wetter.status == .approved && wetter.enabled && wetter.collision == nil)
        #expect(wetter.arguments == ["ort (Text, Pflicht) – Stadt", "tage (ganze Zahl, Standard 1, ab 1 bis 3)",
                                     "einheit (celsius | fahrenheit, Standard „celsius“)"])
        #expect(wetter.behavior == "Läuft still (nach Fremdinhalt fragt Lotse trotzdem) · Zeitlimit 30 s · nur lesend")
        let open = try #require(rows.first { $0.name == "open" })
        #expect(open.collision == "Im Modell „tool_open“ (Name belegt)" && open.behavior == "Kündigt an · Zeitlimit 30 s")
        let broken = try #require(rows.first { $0.name == "kaputt" })
        #expect(!broken.isValid && broken.summary.contains("nicht ausführbar") && broken.collision == nil)
        #expect(r.model.activeCount == 2)
    }

    @Test func newToolWaitsForApproval() async throws {
        let r = try await make()
        try Self.tool("neu", in: r.home.toolsDirectory)
        #expect(!r.model.rows.contains { $0.name == "neu" })
        await r.model.reload()
        let row = try #require(r.model.rows.first { $0.name == "neu" })
        #expect(row.status == .waiting && row.isWaiting && row.statusText == ApprovalTexts.statusWaiting)
        #expect(r.model.activeCount == 2)
    }

    @Test func toggleSavesAndAppliesAtOnce() async throws {
        let r = try await make()
        let row = try #require(r.model.rows.first { $0.name == "wetter" })
        await r.model.setEnabled(false, for: row)
        #expect(r.rules.effective.disabledTools == ["wetter"] && r.rules.pending == nil)
        #expect(try Settings.decode(Data(contentsOf: r.file)).disabledTools == ["wetter"])
        #expect(r.model.rows.first { $0.name == "wetter" }?.enabled == false && r.model.activeCount == 1)
        // Wieder an aus dem Reiter: ohne Rückfrage, das ist die Bestätigung.
        await r.model.setEnabled(true, for: row)
        #expect(r.rules.effective.disabledTools.isEmpty && r.rules.pending == nil)
    }

    @Test func invalidShowsOffAndCannotBeSwitchedOn() async throws {
        let r = try await make(disabled: ["kaputt"])
        let broken = try #require(r.model.rows.first { $0.name == "kaputt" })
        #expect(!broken.canToggle && !broken.isOn)
        await r.model.setEnabled(true, for: broken)
        #expect(r.rules.effective.disabledTools == ["kaputt"])
        // Nicht abgeschaltet, aber ungültig: trotzdem aus.
        let other = try #require(try await make().model.rows.first { $0.name == "kaputt" })
        #expect(other.enabled && !other.isOn && !other.canToggle)
    }

    @Test func createToolMakesTemplateRevealsItAndItWaits() async throws {
        let r = try await make()
        await r.model.createTool()
        #expect(r.model.saveError == nil)
        let row = try #require(r.model.rows.first { $0.name == "roll-dice" })
        #expect(row.isValid && row.status == .waiting && row.arguments.first?.hasPrefix("sides (ganze Zahl") == true)
        #expect(r.revealed.urls.map(\.lastPathComponent) == ["TOOL.md"])
        await r.model.createTool()
        #expect(r.model.rows.contains { $0.name == "roll-dice-2" })
    }

    @Test func showInFinderSelectsToolFile() async throws {
        let r = try await make()
        r.model.showInFinder(try #require(r.model.rows.first { $0.name == "open" }))
        #expect(r.revealed.urls.map { $0.pathComponents.suffix(2) } == [["open", "TOOL.md"]])
    }
}
