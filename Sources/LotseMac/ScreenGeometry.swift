import CoreGraphics

public nonisolated enum ScreenGeometry {
    /// AppKit (Ursprung unten links am Hauptbildschirm) → Quartz (oben links), `primaryHeight` = Höhe des Hauptbildschirms
    /// (`NSScreen.screens[0].frame.maxY`). Gilt für Bildschirme über, unter und neben dem Hauptbildschirm.
    public static func quartz(_ r: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    public static func quartz(_ p: CGPoint, primaryHeight: CGFloat) -> CGPoint { CGPoint(x: p.x, y: primaryHeight - p.y) }

    /// Notch-Rechteck in AppKit-Koordinaten (Ursprung unten links); nil ohne Notch.
    public static func notchRect(screenFrame: CGRect, leftAuxWidth: CGFloat, rightAuxWidth: CGFloat, safeTop: CGFloat) -> CGRect? {
        let width = screenFrame.width - leftAuxWidth - rightAuxWidth
        guard safeTop > 0, leftAuxWidth > 0, rightAuxWidth > 0, width > 0 else { return nil }
        return CGRect(x: screenFrame.minX + leftAuxWidth, y: screenFrame.maxY - safeTop, width: width, height: safeTop)
    }

    /// Index des Bildschirms, den `window` (Bildschirmpunkte, oben links) am stärksten überlappt; sonst der mit Ursprung (0, 0), sonst 0.
    public static func bestDisplay(_ frames: [CGRect], overlapping window: CGRect?) -> Int {
        let area: (CGRect) -> CGFloat = { f in
            let i = f.intersection(window ?? .null)
            return i.isNull ? 0 : i.width * i.height
        }
        if let best = frames.indices.max(by: { area(frames[$0]) < area(frames[$1]) }), area(frames[best]) > 0 { return best }
        return frames.firstIndex { $0.origin == .zero } ?? 0
    }

    /// Aufnahmebereich: `rect` (Fenster) begrenzt auf den Bildschirm, den es am stärksten überlappt;
    /// ohne `rect` oder ohne Überlappung der ganze Bildschirm nach `bestDisplay`.
    public static func captureArea(_ frames: [CGRect], rect: CGRect?) -> (display: Int, area: CGRect) {
        let i = bestDisplay(frames, overlapping: rect)
        let clipped = rect?.intersection(frames[i]) ?? .null
        return (i, clipped.isEmpty ? frames[i] : clipped)
    }
}
