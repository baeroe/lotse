import AppKit
import Observation
import SwiftUI

/// Einstellungsfenster wie in Apples Apps: Symbol-Reiter in der Fensterleiste (`NSToolbar`, Stil `.preference`),
/// Fenstertitel = aktiver Reiter, feste Breite, Höhe je Reiter (animiert), nur das Protokoll darf höher werden.
public final class SettingsWindowController: NSObject, NSToolbarDelegate {
    @Observable public final class Selection { public var tab = 0; public var windowOpen = false; public init() {} }

    private let general: SettingsViewModel
    private let loginItem: LoginItemModel
    private let voice: VoiceViewModel
    private let memory: MemoryViewModel
    private let protocolModel: ProtocolViewModel
    private let mcp: MCPSettingsViewModel
    private let skills: SkillsViewModel
    private let tools: ToolsViewModel
    private let packs: PacksViewModel
    private let notices: NoticesViewModel
    /// Wartende Änderungen (Reiter „Änderungen“, Zahl als Plakette an seinem Symbol).
    public let changes: ChangesModel
    private let permissions: [Permission: PermissionStatus]?
    private let selection = Selection()
    private var window: NSWindow?
    /// Vom Nutzer gezogene Höhe des Protokolls, solange die App läuft.
    private var logHeight: CGFloat?
    /// Nutzbarer Bildschirmbereich für Tests; sonst der des Fensters bzw. des Hauptbildschirms.
    var visibleFrameOverride: CGRect?

    /// `permissions`: feste Stände statt der echten, nur für `--render-shots`.
    public init(general: SettingsViewModel, memory: MemoryViewModel, protocolModel: ProtocolViewModel, mcp: MCPSettingsViewModel,
                skills: SkillsViewModel, tools: ToolsViewModel, packs: PacksViewModel? = nil, voice: VoiceViewModel? = nil,
                notices: NoticesViewModel? = nil, changes: ChangesModel = ChangesModel(), permissions: [Permission: PermissionStatus]? = nil,
                loginItem: LoginItemModel = LoginItemModel(service: FixedLoginItem())) {
        self.general = general
        self.loginItem = loginItem
        self.voice = voice ?? VoiceViewModel.live(settings: general)
        self.memory = memory
        self.protocolModel = protocolModel
        self.mcp = mcp
        self.skills = skills
        self.tools = tools
        self.packs = packs ?? PacksViewModel(manager: nil)
        self.notices = notices ?? NoticesViewModel(settings: general)
        self.changes = changes
        self.permissions = permissions
    }

    /// Gleiche Ansicht wie im Fenster (ohne Fensterleiste).
    public static func content(general: SettingsViewModel, loginItem: LoginItemModel, voice: VoiceViewModel, notices: NoticesViewModel, memory: MemoryViewModel,
                               protocolModel: ProtocolViewModel, mcp: MCPSettingsViewModel, skills: SkillsViewModel, tools: ToolsViewModel,
                               packs: PacksViewModel, changes: ChangesModel, selection: Selection,
                               permissions: [Permission: PermissionStatus]? = nil) -> some View {
        Content(general: general, loginItem: loginItem, voice: voice, notices: notices, memory: memory, protocolModel: protocolModel, mcp: mcp, skills: skills, tools: tools,
                packs: packs, changes: changes, selection: selection, permissions: permissions)
    }

    /// Eigene View, damit `body` `selection.tab` beobachtet; außerhalb von `body` gelesen, schaltet der Reiter nicht um.
    private struct Content: View {
        let general: SettingsViewModel
        let loginItem: LoginItemModel
        let voice: VoiceViewModel
        let notices: NoticesViewModel
        let memory: MemoryViewModel
        let protocolModel: ProtocolViewModel
        let mcp: MCPSettingsViewModel
        let skills: SkillsViewModel
        let tools: ToolsViewModel
        let packs: PacksViewModel
        let changes: ChangesModel
        let selection: Selection
        var permissions: [Permission: PermissionStatus]?

        var body: some View {
            Group {
                switch SettingsTab(rawValue: selection.tab) ?? .general {
                case .general: GeneralTab(model: general, loginItem: loginItem)
                case .voice: VoiceTab(model: voice)
                case .notices: NoticesTab(model: notices)
                case .approvals: ApprovalsTab(model: general)
                case .memory: MemoryTab(model: memory)
                case .log: ProtocolTab(model: protocolModel, general: general, active: selection.windowOpen)
                case .mcp: MCPTab(model: mcp, active: selection.windowOpen)
                case .skills: SkillsTab(model: skills, active: selection.windowOpen)
                case .tools: ToolsTab(model: tools, active: selection.windowOpen)
                case .packs: PacksTab(model: packs, active: selection.windowOpen)
                case .permissions: permissions.map { PermissionsView(sample: $0, terminals: [AutomationRow.Terminal(bundleID: "com.mitchellh.ghostty", name: "Ghostty", status: .granted), AutomationRow.Terminal(bundleID: "com.apple.Terminal", name: "Terminal", status: .notDetermined)]) } ?? PermissionsView()
                case .changes: ChangesTab(model: changes)
                }
            }
            .frame(minWidth: SettingsTab.width, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    /// Neuer Stand der wartenden Änderungen: Liste und Plakette nachziehen. true, wenn etwas Neues dabei ist (`ChangesModel.update`).
    @discardableResult
    public func updateChanges(_ items: [ReviewItem]) -> Bool {
        let fresh = changes.update(items)
        if let item = window?.toolbar?.items.first(where: { $0.itemIdentifier == Self.identifier(.changes) }) { applyBadge(to: item) }
        return fresh
    }

    /// Ein Blatt ist offen (z. B. MCP-Server bearbeiten): ein Reiterwechsel schlösse es samt Eingaben.
    public var hasOpenSheet: Bool { window?.attachedSheet != nil }

    private func applyBadge(to item: NSToolbarItem) {
        let count = changes.items.count
        item.badge = count > 0 ? .count(count) : nil
    }

    public func show(tab: Int = 0) {
        selection.windowOpen = true
        let w = prepareWindow(tab: tab, animate: window?.isVisible == true)
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        Task { await general.refreshModels() }
    }

    /// Baut das Fenster bei Bedarf und wählt den Reiter, ohne es zu zeigen; `--render-shots` nimmt es so auf.
    @discardableResult
    public func prepareWindow(tab: Int, animate: Bool = false) -> NSWindow {
        let w = window ?? makeWindow()
        window = w
        select(SettingsTab(rawValue: tab) ?? .general, animate: animate)
        return w
    }

    private func makeWindow() -> NSWindow {
        let first = SettingsTab.general
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: SettingsTab.width, height: first.height),
                               styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: Self.content(general: general, loginItem: loginItem, voice: voice, notices: notices, memory: memory, protocolModel: protocolModel, mcp: mcp,
                                                        skills: skills, tools: tools, packs: packs, changes: changes, selection: selection,
                                                        permissions: permissions))
        host.sizingOptions = [] // Die Größe bestimmt der Reiter, nicht der Inhalt.
        w.contentView = host
        let toolbar = NSToolbar(identifier: "LotseSettings")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        w.toolbar = toolbar
        w.toolbarStyle = .preference
        w.isReleasedWhenClosed = false
        w.center()
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [selection, general, memory, voice] _ in
            // Das Fenster bleibt erhalten; onDisappear der Ansicht kommt nicht verlässlich. Angefangene Texte nicht verlieren.
            MainActor.assumeIsolated {
                selection.windowOpen = false
                general.stopRecordingKey()
                voice.stopSpeaking()
                Task {
                    await general.commitInstructions()
                    await memory.commitDrafts()
                }
            }
        }
        // queue nil: läuft sofort beim Posten (AppKit postet auf dem Main Thread).
        NotificationCenter.default.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: w, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let w = self.window, SettingsTab(rawValue: self.selection.tab) == .log else { return }
                self.logHeight = w.contentLayoutRect.height
            }
        }
        return w
    }

    private func select(_ tab: SettingsTab, animate: Bool) {
        guard let w = window else { return }
        selection.tab = tab.rawValue
        w.title = tab.title
        w.toolbar?.selectedItemIdentifier = Self.identifier(tab)
        if tab.isResizable { w.styleMask.insert(.resizable) } else { w.styleMask.remove(.resizable) }
        let chrome = w.frame.height - w.contentLayoutRect.height
        let visible = visibleFrameOverride ?? (w.screen ?? NSScreen.main)?.visibleFrame
        let frame = tab.frame(from: w.frame, contentHeight: tab == .log ? logHeight : nil, chrome: chrome, visible: visible)
        let content = frame.height - chrome
        w.contentMinSize = NSSize(width: SettingsTab.width, height: min(tab.minHeight, content))
        w.contentMaxSize = NSSize(width: SettingsTab.width,
                                  height: tab.isResizable ? (visible.map { $0.height - chrome } ?? .greatestFiniteMagnitude) : content)
        w.setFrame(frame, display: true, animate: animate)
    }

    @objc private func toolbarItemClicked(_ sender: NSToolbarItem) {
        guard let tab = SettingsTab.allCases.first(where: { Self.identifier($0) == sender.itemIdentifier }) else { return }
        select(tab, animate: window?.isVisible == true)
    }

    private static func identifier(_ tab: SettingsTab) -> NSToolbarItem.Identifier { .init("settings.\(tab.rawValue)") }

    // MARK: NSToolbarDelegate

    public func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                        willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let tab = SettingsTab.allCases.first(where: { Self.identifier($0) == itemIdentifier }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = tab.title // VoiceOver liest nur das, kein gleichlautender Tooltip
        let image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: nil)
        image?.accessibilityDescription = "" // sonst brächte das Symbol seine eigene, englische Beschreibung („Gear shape“) mit
        item.image = image
        item.target = self
        item.action = #selector(toolbarItemClicked(_:))
        if tab == .changes { applyBadge(to: item) }
        return item
    }

    public func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { SettingsTab.allCases.map(Self.identifier) }
    public func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { SettingsTab.allCases.map(Self.identifier) }
    public func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { SettingsTab.allCases.map(Self.identifier) }
}
