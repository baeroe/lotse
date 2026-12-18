import AppKit
import Foundation
import LotseCore
import Testing
@testable import LotseMac

@Suite struct SettingsTabTests {
    @Test func tabsKeepOrderAndTitles() {
        #expect(SettingsTab.allCases.map(\.rawValue) == Array(0...11))
        #expect(SettingsTab.allCases.map(\.title)
            == ["Allgemein", "Stimme", "Meldungen", "Rückfragen", "Gedächtnis", "Protokoll", "MCP-Server", "Skills", "Tools", "Pakete", "Berechtigungen",
               "Änderungen"])
    }

    @Test func everySymbolExists() {
        for tab in SettingsTab.allCases {
            #expect(NSImage(systemSymbolName: tab.symbol, accessibilityDescription: nil) != nil, "\(tab.symbol)")
        }
    }

    @Test func onlyTheLogIsResizable() {
        #expect(SettingsTab.allCases.filter(\.isResizable) == [.log])
        for tab in SettingsTab.allCases where !tab.isResizable { #expect(tab.minHeight == tab.height) }
        #expect(SettingsTab.log.minHeight < SettingsTab.log.height)
    }

    @Test func frameKeepsTopLeftAndWidth() {
        let current = CGRect(x: 100, y: 300, width: 620, height: 500) // Oberkante bei 800
        let frame = SettingsTab.permissions.frame(from: current, chrome: 80)
        #expect(frame == CGRect(x: 100, y: 800 - (SettingsTab.permissions.height + 80), width: SettingsTab.width,
                                height: SettingsTab.permissions.height + 80))
    }

    @Test func frameFitsIntoASmallScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1280, height: 600) // sichtbarer Bereich ohne Menüleiste und Dock
        let current = CGRect(x: 100, y: 200, width: 620, height: 300) // Oberkante bei 500
        let frame = SettingsTab.general.frame(from: current, chrome: 80, visible: screen)
        #expect(frame.height == 600)
        #expect(frame.minY == 0 && frame.maxY == 600) // nach oben geschoben, statt unten herauszuragen
        // Passt der Reiter, bleibt die Oberkante.
        let small = SettingsTab.permissions.frame(from: current, chrome: 80, visible: screen)
        #expect(small.maxY == 500 && small.height == SettingsTab.permissions.height + 80)
    }

    @Test func logKeepsDraggedHeightButNotBelowMinimum() {
        let current = CGRect(x: 0, y: 0, width: 620, height: 600)
        #expect(SettingsTab.log.frame(from: current, contentHeight: 900, chrome: 80).height == 980)
        #expect(SettingsTab.log.frame(from: current, contentHeight: 100, chrome: 80).height == SettingsTab.log.minHeight + 80)
    }
}

/// Echtes, nie gezeigtes Fenster: Titel, gewählter Reiter, Größe je Reiter.
@Suite struct SettingsWindowTests {
    /// Nutzbarer Bereich eines Bildschirms, auf den jeder Reiter passt. Ohne ihn hinge das Ergebnis am echten Bildschirm: auf einem
    /// kleinen (CI-Runner) wird das Fenster gekappt, und die Größen je Reiter stimmen nicht mehr.
    static let screen = CGRect(x: 0, y: 0, width: 2560, height: 1600)

    func controller() async throws -> SettingsWindowController {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-window-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = SettingsStore(fileURL: dir.appendingPathComponent("settings.json"))
        await store.load()
        let general = SettingsViewModel(store: store, llm: StubLLM(models: []))
        let controller = SettingsWindowController(
            general: general,
            memory: MemoryViewModel(store: MemoryStore(fileURL: nil)),
            protocolModel: ProtocolViewModel(directory: dir),
            mcp: MCPSettingsViewModel(fileURL: dir.appendingPathComponent("mcp.json"), manager: FakeManager(), secrets: FakeSecrets()),
            skills: SkillsViewModel(catalog: SkillCatalog(root: dir.appendingPathComponent("skills")), settings: general),
            tools: ToolsViewModel(catalog: ToolCatalog(root: dir.appendingPathComponent("tools")), settings: general, reveal: { _ in }),
            permissions: [:])
        controller.visibleFrameOverride = Self.screen
        return controller
    }

    @Test func titleToolbarAndSizeFollowTheTab() async throws {
        let settings = try await controller()
        for tab in SettingsTab.allCases {
            let window = settings.prepareWindow(tab: tab.rawValue)
            #expect(window.title == tab.title)
            #expect(window.toolbar?.selectedItemIdentifier?.rawValue == "settings.\(tab.rawValue)")
            #expect(window.toolbarStyle == .preference)
            #expect(window.styleMask.contains(.resizable) == tab.isResizable)
            #expect(window.contentLayoutRect.size == CGSize(width: SettingsTab.width, height: tab.height))
        }
    }

    @Test func switchingTabsKeepsTheTopEdge() async throws {
        let settings = try await controller()
        let top = settings.prepareWindow(tab: SettingsTab.general.rawValue).frame.maxY
        #expect(settings.prepareWindow(tab: SettingsTab.permissions.rawValue).frame.maxY == top)
        #expect(settings.prepareWindow(tab: SettingsTab.log.rawValue).frame.maxY == top)
    }

    @Test func fixedTabAfterDraggedLogHasItsOwnHeight() async throws {
        let settings = try await controller()
        let window = settings.prepareWindow(tab: SettingsTab.log.rawValue)
        window.setFrameTopLeftPoint(NSPoint(x: 100, y: Self.screen.maxY - 100)) // nicht dort, wo `center()` auf dem echten Bildschirm es hinlegt
        var taller = window.frame
        taller.origin.y -= 200
        taller.size.height += 200
        window.setFrame(taller, display: false)
        NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: window)
        settings.prepareWindow(tab: SettingsTab.general.rawValue)
        #expect(window.contentLayoutRect.height == SettingsTab.general.height)
        #expect(!window.styleMask.contains(.resizable))
        #expect(window.frame.maxY == taller.maxY)
        settings.prepareWindow(tab: SettingsTab.log.rawValue)
        #expect(window.contentLayoutRect.height == SettingsTab.log.height + 200)
    }

    @Test func windowIsCappedToTheScreen() async throws {
        let settings = try await controller()
        settings.visibleFrameOverride = CGRect(x: 0, y: 0, width: 1280, height: 500)
        let window = settings.prepareWindow(tab: SettingsTab.general.rawValue)
        #expect(window.frame.height == 500)
        #expect(window.contentLayoutRect.height < SettingsTab.general.height) // Inhalt scrollt
    }

    @Test func toolbarItemsAreLabelledOnce() async throws {
        let settings = try await controller()
        let window = settings.prepareWindow(tab: 0)
        for item in window.toolbar?.items ?? [] {
            #expect(item.image?.accessibilityDescription == nil)
            #expect(item.toolTip == nil)
            #expect(!item.label.isEmpty)
        }
    }

    @Test func unknownTabFallsBackToGeneral() async throws {
        let settings = try await controller()
        #expect(settings.prepareWindow(tab: 42).title == "Allgemein")
    }

    /// Zahl am Reiter „Änderungen“ folgt dem Stand, auch wenn das Fenster erst danach entsteht; ohne Wartendes keine.
    @Test func changesTabShowsTheCountAsBadge() async throws {
        let settings = try await controller()
        settings.updateChanges([sampleItem("a", "1"), sampleItem("b", "1")])
        let window = settings.prepareWindow(tab: SettingsTab.general.rawValue)
        let item = try #require(window.toolbar?.items.first { $0.itemIdentifier.rawValue == "settings.\(SettingsTab.changes.rawValue)" })
        #expect(item.badge?.text == "2")
        settings.updateChanges([sampleItem("a", "1")])
        #expect(item.badge?.text == "1")
        settings.updateChanges([])
        #expect(item.badge == nil)
    }
}

func sampleItem(_ id: String, _ version: String) -> ReviewItem {
    ReviewItem(id: id, version: version, title: id, subtitle: "", meanwhile: "", detail: "", runsCode: false,
               accept: { nil }, discard: { nil })
}

/// Nur Neues soll den Reiter „Änderungen“ nach vorn holen (`ChangesModel.update`).
@Suite struct ChangesModelTests {
    @Test func onlyNewEntriesOrVersionsAreFresh() {
        let model = ChangesModel()
        #expect(model.update([]) == false)
        #expect(model.update([sampleItem("a", "1")]))
        #expect(model.update([sampleItem("a", "1")]) == false) // derselbe Stand: nicht erneut nach vorn
        #expect(model.update([sampleItem("a", "1"), sampleItem("b", "1")]))
        #expect(model.update([sampleItem("b", "1")]) == false) // Wegfallen zählt nicht
        #expect(model.update([sampleItem("b", "2")])) // neue Fassung eines wartenden Eintrags
        #expect(model.update([]) == false)
        #expect(model.update([sampleItem("b", "2")])) // nach „nichts wartet“ ist es wieder neu
    }

    @Test func selectionStaysOrFallsBackToTheFirst() {
        let model = ChangesModel()
        model.update([sampleItem("a", "1"), sampleItem("b", "1")])
        #expect(model.selection == "a")
        model.selection = "b"
        model.update([sampleItem("a", "1"), sampleItem("b", "2")])
        #expect(model.selection == "b")
        model.update([sampleItem("c", "1")])
        #expect(model.selection == "c")
    }
}
