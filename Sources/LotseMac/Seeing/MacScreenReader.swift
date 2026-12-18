import AppKit
import CoreGraphics
import LotseCore

public nonisolated struct MacScreenReader: ScreenReading {
    private let ax: AXReader
    private let capturer: ScreenCapturer

    public init(ax: AXReader, capturer: ScreenCapturer) { self.ax = ax; self.capturer = capturer }

    /// Das vordere Fenster; liegt es auf keinem Bildschirm (oder fehlt), der ganze Bildschirm mit dem Mauszeiger.
    public func screenshot() async throws -> Screenshot {
        let window = await ax.activeWindow()
        var shot = try await capturer.capture(rect: window?.frame ?? Self.pointerDisplay())
        if let window, shot.captureRect.intersects(window.frame) { shot.window = window }
        return shot
    }

    /// Im Hintergrund nur das Fenster selbst (auch verdeckt); ist die App vorn, wie ohne `app`.
    public func screenshot(app: String) async throws -> Screenshot {
        let (window, background) = try await ax.window(app: app)
        if background {
            var shot = try await capturer.capture(window: window)
            shot.window = window
            shot.background = true
            return shot
        }
        var shot = try await capturer.capture(rect: window.frame)
        if shot.captureRect.intersects(window.frame) { shot.window = window }
        return shot
    }

    public func frontContext() async -> FrontContext { await ax.frontContext() }

    public func displays() async -> DisplayList {
        let window = await ax.activeWindow()
        return DisplayList(await Self.displayInfos(), window: window?.frame, pointer: CGEvent(source: nil)?.location)
    }

    public func screenshot(display id: UInt32) async throws -> Screenshot { try await capturer.capture(display: id) }

    /// Bildschirme mit Namen und Notch aus `NSScreen`, Rahmen aus Quartz (oben links).
    static func displayInfos() async -> [DisplayInfo] {
        let screens = await MainActor.run {
            NSScreen.screens.compactMap { screen -> (UInt32, String, Bool)? in
                guard let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
                return (n.uint32Value, screen.localizedName, screen.safeAreaInsets.top > 0)
            }
        }
        return ScreenCapturer.displayFrames().map { d in
            let s = screens.first { $0.0 == d.id }
            return DisplayInfo(id: d.id, name: s?.1 ?? "Display \(d.id)", frame: d.frame, notch: s?.2 ?? false)
        }
    }

    /// Rahmen des Bildschirms mit dem Mauszeiger (ohne Fenster nimmt `screenshot` den); nil = unbekannt.
    private static func pointerDisplay() -> CGRect? {
        guard let p = CGEvent(source: nil)?.location else { return nil }
        return ScreenCapturer.displayFrames().first { $0.frame.contains(p) }?.frame
    }
}
