import AppKit
import LotseCore
import SwiftUI

/// Zeichen in der Menüleiste: der Indikator der Insel als Vorlagenbild (Template), damit macOS es für helle und dunkle Leiste,
/// hervorgehoben und abgeblendet selbst einfärbt: zwei verflochtene Ringe wie die Ringwelle. Ohne Gesicht: bei 18 pt und 1x
/// wären die Augen ein bis zwei Pixel, das Zeichen läse sich als Fleck oder gewöhnlicher Smiley. Zustände zeigt es nicht (das
/// Segelboot vorher tat es auch nicht).
public enum StatusIcon {
    public static let size = NSSize(width: 18, height: 18)

    /// Feste Kennung des Zeichens: `NSStatusItem.autosaveName` und Accessibility-Kennung des Knopfs. Menüleisten-Verwalter wie
    /// Thaw erkennen ein Zeichen an seiner AXIdentifier, fehlt sie, an AXTitle bzw. AXDescription. Die Beschreibung wechselte
    /// früher mit dem Punkt, darum lernte Thaw einen wechselnden Titel und ordnete das Zeichen neu ein.
    public static let identifier = "Lotse"

    /// Bild und Accessibility des Knopfs in der Menüleiste: Kennung und Beschreibung („Lotse“) bleiben fest, der Punkt steht nur
    /// im Bild und im Wert (für VoiceOver).
    public static func apply(to button: NSButton, badge: Bool) {
        button.image = image(badge: badge)
        button.setAccessibilityIdentifier(identifier)
        button.setAccessibilityValue(badge ? L("Dringende Meldungen") : nil)
    }

    /// `badge`: Punkt oben rechts, solange dringende Meldungen offen sind (Design-Nachtrag Meldungen).
    public static func image(badge: Bool = false) -> NSImage {
        let image = NSImage(size: size, flipped: true) { rect in
            guard let cg = NSGraphicsContext.current?.cgContext else { return false }
            draw(cg, in: rect)
            if badge { drawBadge(cg, in: rect) }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Lotse" // nie mit dem Zustand: Menüleisten-Verwalter erkennen das Zeichen daran
        return image
    }

    /// Voller Punkt oben rechts mit freigestelltem Rand, damit er sich vom Zeichen abhebt.
    static func drawBadge(_ c: CGContext, in rect: CGRect) {
        let dot = CGRect(x: rect.maxX - 7, y: rect.minY, width: 7, height: 7)
        c.saveGState()
        c.setBlendMode(.clear)
        c.fillEllipse(in: dot.insetBy(dx: -1.5, dy: -1.5))
        c.restoreGState()
        c.setFillColor(NSColor.black.cgColor)
        c.fillEllipse(in: dot)
    }

    /// Schwarz mit Deckkraft (Vorlagenbild). Mitte und Radius passen auf ganze Pixel bei 1x und 2x. Zwei gewellte Ringe in
    /// Gegenphase, die sich achtmal kreuzen (Zopf wie die Stränge der Ringwelle): der kräftige vorn, der feine dahinter.
    static func draw(_ c: CGContext, in rect: CGRect) {
        let cx = rect.midX, cy = rect.midY, R = 6.75
        c.setLineCap(.round)
        c.setLineJoin(.round)
        for (phase, width, alpha) in [(0.0, 1.3, 1.0), (Double.pi, 1.0, 0.6)] {
            let path = CGMutablePath()
            let n = 96
            for k in 0...n {
                let phi = Double(k) / Double(n) * 2 * .pi
                let r = R + 0.9 * sin(4 * phi + phase)
                let p = CGPoint(x: cx + sin(phi) * r, y: cy - cos(phi) * r)
                if k == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            path.closeSubpath()
            c.setStrokeColor(NSColor.black.withAlphaComponent(alpha).cgColor)
            c.setLineWidth(width)
            c.addPath(path)
            c.strokePath()
        }
    }
}

/// Bild zum Prüfen (`--render-shots`): das Zeichen und das mit Punkt (dringende Meldungen) auf heller und dunkler Leiste, so
/// gefärbt wie macOS ein Vorlagenbild färbt, daneben Systemzeichen zum Vergleich.
public struct StatusIconSheet: View {
    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            ForEach([false, true], id: \.self) { dark in
                HStack(spacing: 14) {
                    Image(nsImage: StatusIcon.image())
                        .renderingMode(.template)
                        .foregroundStyle(dark ? Color.white : Color.black.opacity(0.85))
                        .frame(width: 18, height: 18)
                    // Mit Punkt: dringende Meldungen offen.
                    Image(nsImage: StatusIcon.image(badge: true))
                        .renderingMode(.template)
                        .foregroundStyle(dark ? Color.white : Color.black.opacity(0.85))
                        .frame(width: 18, height: 18)
                    Image(systemName: "sailboat").font(.system(size: 14)).foregroundStyle(dark ? Color.white : Color.black.opacity(0.85))
                    Image(systemName: "wifi").font(.system(size: 14)).foregroundStyle(dark ? Color.white : Color.black.opacity(0.85))
                }
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(dark ? Color(white: 0.12) : Color(white: 0.93))
            }
        }
    }
}
