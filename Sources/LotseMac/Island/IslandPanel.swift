import AppKit
import LotseCore
import SwiftUI

/// Randloses, nicht aktivierbares Panel über der Menüleiste, oben mittig (Design 5.9). Klicks gehen hindurch. Steht auf dem
/// Bildschirm, an dem gerade gearbeitet wird (`Displays.working`: vorderes Fenster, sonst Mauszeiger, sonst `NSScreen.main`),
/// gewählt beim Start und zu Beginn jedes sichtbaren Vorgangs (Ruhe → etwas anderes), nie mitten darin.
public final class IslandPanel {
    /// Breiteste Blase (420) samt Schatten und Zeichenfläche des Indikators (260).
    private static let width: CGFloat = 640
    /// Höchste Insel: Notch 37 + 6 + Indikator 48 + 12 + Blase 280 (Rückfrage bis 340) samt Schatten; höchstens der Bildschirm.
    private static let height: CGFloat = 460
    /// Über allen anderen Fenstern (auch Vollbild und Bildschirmschoner-Ebene): die Rückfrage bleibt immer sichtbar.
    static let level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)

    private let model: IslandModel
    private let panel: KeylessPanel
    private let hosting: NSHostingView<IslandRoot>
    private var observer: NSObjectProtocol?
    /// Solange eine Wachen-Meldung mit „Stopp“ steht: prüft alle 50 ms, ob der Zeiger über dem Knopf ist, und nimmt nur dann
    /// Klicks an (sonst gehen sie wie immer hindurch).
    private var hover: Task<Void, Never>?
    /// Bildschirm, auf dem die Insel steht (`NSScreenNumber`); nil = noch keiner.
    private var screenID: CGDirectDisplayID?
    private var lastMode = IslandMode.idle

    public init(model: IslandModel) {
        self.model = model
        panel = KeylessPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 200),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = Self.level
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        hosting = FirstClickHostingView(rootView: IslandRoot(model: model, bar: 24))
        hosting.sizingOptions = [] // Das Panel hat eine feste Größe; SwiftUI zeichnet nur die Form darin.
        panel.contentView = hosting
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // An- oder abgesteckt, zugeklappt: auf demselben Bildschirm bleiben, wenn es ihn noch gibt.
            MainActor.assumeIsolated { self?.place(choose: false) }
        }
        model.modeObservers.append { [weak self] mode in self?.modeChanged(mode) }
        model.listObservers.append { [weak self] shown in self?.listChanged(shown) }
    }

    private func modeChanged(_ mode: IslandMode) {
        if lastMode == .idle, mode != .idle { place(choose: true) }
        lastMode = mode
        updateHover()
    }

    /// Liste in Ruhe angetippt: Bildschirm wählen wie zu Beginn jedes Vorgangs; Klicks nur über den Einträgen.
    private func listChanged(_ shown: Bool) {
        if shown, lastMode == .idle { place(choose: true) }
        updateHover()
    }

    /// Solange ein Knopf („Stopp“, „Öffnen“) oder die Liste zu sehen ist: alle 50 ms prüfen, ob der Zeiger darüber ist, und nur
    /// dann Klicks annehmen (sonst gehen sie wie immer hindurch).
    private func updateHover() {
        hover?.cancel()
        hover = nil
        panel.ignoresMouseEvents = true
        let button = switch lastMode {
        case .watch(let id?, _, _) where !id.isEmpty: true
        case .notice(_, _, _, true, _): true
        default: false
        }
        guard button || model.showsList else { return }
        hover = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let frames = [model.actionButtonFrame].compactMap { $0 } + model.listFrames.values
                let mouse = NSEvent.mouseLocation
                let inside = frames.contains { Self.screenRect($0, in: panel.frame).contains(mouse) }
                if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    /// SwiftUI-Rahmen (oben links im Fenster) → Bildschirmkoordinaten (unten links).
    static func screenRect(_ r: CGRect, in frame: NSRect) -> NSRect {
        NSRect(x: frame.minX + r.minX, y: frame.maxY - r.maxY, width: r.width, height: r.height)
    }

    isolated deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    public func show() {
        place(choose: true)
        panel.orderFrontRegardless()
    }

    /// `choose`: neu wählen (Bildschirm, an dem gearbeitet wird); sonst der bisherige, solange es ihn gibt.
    private func place(choose: Bool) {
        let screens = NSScreen.screens
        let kept = choose ? nil : screens.first { Self.id(of: $0) == screenID }
        guard let screen = kept ?? Self.workingScreen(screens) else { return }
        screenID = Self.id(of: screen)
        let frame = screen.frame
        let notch = Self.notch(of: screen)
        let height = min(Self.height, frame.height)
        let midX = notch?.midX ?? frame.midX
        // Das Panel steht fest (ein animierter Fensterrahmen liefe über den Fensterserver und ruckelte gegen die Feder); es
        // klickt durch, animiert wird nur der Inhalt.
        panel.setFrame(NSRect(x: (midX - Self.width / 2).rounded(), y: frame.maxY - height, width: Self.width, height: height), display: true)
        hosting.rootView = IslandRoot(model: model, bar: Self.bar(notch: notch))
    }

    private static func id(of screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// Bildschirm des vorderen Fensters (größter Anteil), sonst der mit dem Mauszeiger, sonst `NSScreen.main`. Alles in
    /// Quartz-Koordinaten (oben links, Ursprung am Hauptbildschirm), wie `CGWindowList` sie liefert.
    public static func workingScreen(_ screens: [NSScreen]) -> NSScreen? {
        guard let primary = screens.first else { return nil }
        let height = primary.frame.maxY
        let frames = screens.map { ScreenGeometry.quartz($0.frame, primaryHeight: height) }
        let pointer = ScreenGeometry.quartz(NSEvent.mouseLocation, primaryHeight: height)
        let fallback = NSScreen.main.flatMap { main in screens.firstIndex { $0 === main } }
        return Displays.working(frames, window: frontWindowFrame(), pointer: pointer, fallback: fallback).map { screens[$0] }
    }

    /// Rahmen des vordersten normalen Fensters der vorderen App (Quartz); nil ohne Fenster. Braucht kein Recht: Rahmen und
    /// Besitzer liefert `CGWindowList` ohne Bildschirmaufnahme.
    private static func frontWindowFrame() -> CGRect? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        for info in list where (info[kCGWindowOwnerPID as String] as? Int32) == pid && (info[kCGWindowLayer as String] as? Int) == 0 {
            if let bounds = info[kCGWindowBounds as String] as? NSDictionary, let rect = CGRect(dictionaryRepresentation: bounds),
               rect.width > 1, rect.height > 1 {
                return rect
            }
        }
        return nil
    }

    /// Unterkante der Leiste, unter der die Insel beginnt: die Notch, sonst die Menüleiste (externer Bildschirm, ohne Notch).
    static func bar(notch: CGRect?) -> Double {
        if let notch, notch.height > 0 { return Double(notch.height) }
        return max(24, Double(NSStatusBar.system.thickness))
    }

    private static func notch(of screen: NSScreen) -> CGRect? {
        ScreenGeometry.notchRect(
            screenFrame: screen.frame,
            leftAuxWidth: screen.auxiliaryTopLeftArea?.width ?? 0,
            rightAuxWidth: screen.auxiliaryTopRightArea?.width ?? 0,
            safeTop: screen.safeAreaInsets.top
        )
    }
}

/// Der Knopf („Stopp“, „Öffnen“) reagiert beim ersten Klick, obwohl das Panel nie Hauptfenster wird.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class KeylessPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct IslandRoot: View {
    let model: IslandModel
    let bar: Double

    var body: some View {
        IslandView(mode: model.state.mode, pending: model.state.pendingConfirm, bar: bar, pttKey: model.pttKey,
                   level: model.approvalLevel, cloud: model.cloudProvider, preview: model.state.preview, micLevel: model.level,
                   onAction: { id in
                       if case .notice = model.state.mode { model.onNoticeOpen?(id) } else { model.onWatchStop?(id) }
                   }, onActionFrame: { model.actionButtonFrame = $0 },
                   attention: model.showsList ? model.attention : [], listHint: model.listTapped ? model.listHint : nil,
                   onAttention: { model.onAttention?($0) },
                   onListFrame: { id, frame in model.listFrames[id] = frame })
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}
