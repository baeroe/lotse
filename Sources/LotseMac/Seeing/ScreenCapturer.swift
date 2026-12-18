import CoreGraphics
import Foundation
import ImageIO
import LotseCore
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Bildschirmfoto eines Fensters oder eines ganzen Bildschirms, ohne Lotse selbst: Der Filter nimmt alle Fenster dieses
/// Prozesses heraus, also auch die Insel samt Vorschau des letzten Screenshots (`sharingType` bleibt, sonst fehlte die Insel
/// auch in Bildschirmaufnahmen und Freigaben des Nutzers).
public nonisolated struct ScreenCapturer: Sendable {
    public init() {}

    /// Bildschirmrahmen in Punkten, Ursprung oben links (Quartz, wie Accessibility und CGEvent).
    static func displayFrames() -> [(id: CGDirectDisplayID, frame: CGRect)] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &n) == .success else { return [] }
        return ids.prefix(Int(n)).map { ($0, CGDisplayBounds($0)) }
    }

    /// `rect` wird auf seinen Bildschirm begrenzt; nil = Hauptbildschirm.
    public func capture(rect: CGRect?) async throws -> Screenshot {
        guard CGPreflightScreenCaptureAccess() else { throw CapabilityError.permissionMissing("Screen Recording") }
        let displays = Self.displayFrames()
        guard !displays.isEmpty else { throw CapabilityError.failed("No display found.") }
        let (index, area) = ScreenGeometry.captureArea(displays.map(\.frame), rect: rect)
        return try await capture(displays[index], area: area)
    }

    /// Der ganze Bildschirm mit dieser Kennung (`screenshot` mit `display`).
    public func capture(display id: CGDirectDisplayID) async throws -> Screenshot {
        guard CGPreflightScreenCaptureAccess() else { throw CapabilityError.permissionMissing("Screen Recording") }
        guard let chosen = Self.displayFrames().first(where: { $0.id == id }) else {
            throw CapabilityError.failed("The display is no longer connected. Take a new screenshot without display to see the current list.")
        }
        return try await capture(chosen, area: chosen.frame)
    }

    /// `area` (Bildschirmpunkte, oben links) auf dem Bildschirm `chosen`.
    private func capture(_ chosen: (id: CGDirectDisplayID, frame: CGRect), area: CGRect) async throws -> Screenshot {
        let content = try await SCShareableContent.current
        guard let display = content.displays.first(where: { $0.displayID == chosen.id }) else {
            throw CapabilityError.failed("The screen cannot be captured.")
        }
        let own = ProcessInfo.processInfo.processIdentifier
        let filter = SCContentFilter(display: display, excludingApplications: content.applications.filter { $0.processID == own },
                                     exceptingWindows: [])

        // Höchstens 1280 px, nie mehr als nativ.
        let pixelWidth = min(1280, area.width * CGFloat(filter.pointPixelScale)).rounded()
        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(x: area.minX - chosen.frame.minX, y: area.minY - chosen.frame.minY, width: area.width, height: area.height)
        config.width = max(1, Int(pixelWidth))
        config.height = max(1, Int((pixelWidth * area.height / area.width).rounded()))
        config.showsCursor = false

        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return Screenshot(jpeg: try Self.jpeg(image), captureRect: area, png: { Self.png(image) }, preview: Self.preview(image))
    }

    /// Nur dieses Fenster, auch wenn es verdeckt ist oder einer App im Hintergrund gehört (screenshot mit `app`).
    /// `captureRect` ist der Fensterrahmen aus den Bedienungshilfen.
    public func capture(window: FrontWindow) async throws -> Screenshot {
        guard CGPreflightScreenCaptureAccess() else { throw CapabilityError.permissionMissing("Screen Recording") }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let candidates = content.windows.filter { $0.owningApplication?.processID == window.pid && $0.windowLayer == 0 }
        guard let i = Self.bestWindow(candidates.map(\.frame), matching: window.frame) else {
            throw CapabilityError.failed("The window of \"\(ForeignText.line(window.app))\" cannot be captured.")
        }
        let filter = SCContentFilter(desktopIndependentWindow: candidates[i])
        let pixelWidth = min(1280, window.frame.width * CGFloat(filter.pointPixelScale)).rounded()
        let config = SCStreamConfiguration()
        config.width = max(1, Int(pixelWidth))
        config.height = max(1, Int((pixelWidth * window.frame.height / window.frame.width).rounded()))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return Screenshot(jpeg: try Self.jpeg(image), captureRect: window.frame, png: { Self.png(image) }, preview: Self.preview(image))
    }

    /// Index des Fensters, dessen Rahmen zu `frame` passt (Summe der Abweichungen höchstens 8 pt); nil = keins.
    static func bestWindow(_ frames: [CGRect], matching frame: CGRect) -> Int? {
        func distance(_ f: CGRect) -> CGFloat {
            abs(f.minX - frame.minX) + abs(f.minY - frame.minY) + abs(f.width - frame.width) + abs(f.height - frame.height)
        }
        guard let best = frames.indices.min(by: { distance(frames[$0]) < distance(frames[$1]) }), distance(frames[best]) <= 8 else { return nil }
        return best
    }

    /// Verlustfrei, erst wenn `save_screenshot` es braucht.
    static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    /// Vorschau für die Insel: längste Kante höchstens `Screenshot.previewPixels`, nie vergrößert; nil, wenn es nicht geht.
    public static func preview(_ image: CGImage) -> Data? {
        let scale = min(1, Double(Screenshot.previewPixels) / Double(max(image.width, image.height)))
        let w = max(1, Int((Double(image.width) * scale).rounded())), h = max(1, Int((Double(image.height) * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let small = ctx.makeImage() else { return nil }
        return try? jpeg(small)
    }

    private static func jpeg(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CapabilityError.failed("JPEG not created.")
        }
        CGImageDestinationAddImage(dest, image, ["kCGImageDestinationLossyCompressionQuality" as String: 0.7] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw CapabilityError.failed("JPEG not created.") }
        return data as Data
    }
}
