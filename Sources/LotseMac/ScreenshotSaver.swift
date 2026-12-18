import AppKit
import LotseCore

/// Legt Bilder von `save_screenshot` auf den Schreibtisch oder in die Zwischenablage.
public nonisolated struct ScreenshotSaver: ScreenshotSaving {
    public init() {}

    public func saveToDesktop(png: Data, date: Date) async throws -> String {
        let desktop = try FileManager.default.url(for: .desktopDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        return try ScreenshotFile.save(png, in: desktop, date: date)
    }

    public func copyToClipboard(png: Data) async throws {
        try await MainActor.run {
            let board = NSPasteboard.general
            board.clearContents()
            guard board.setData(png, forType: .png) else { throw CocoaError(.fileWriteUnknown) }
        }
    }
}
