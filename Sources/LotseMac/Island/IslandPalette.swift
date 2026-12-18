import AppKit
import LotseCore
import SwiftUI

/// Farben der Insel je Hell/Dunkel (Insel-Entwurf `docs/design/island/island.css`, Variablen --fg … --shadow). Der Indikator
/// hat eigene Farben (`IndicatorTone`), gleich in beiden Erscheinungen.
struct IslandPalette {
    let isDark: Bool
    let fg, muted, glass, line, edge, accent, amber, red, key, shadow: Color

    static func forScheme(_ scheme: ColorScheme) -> IslandPalette { scheme == .dark ? dark : light }

    static func hex(_ rgb: Int, _ opacity: Double = 1) -> Color {
        Color(.sRGB, red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255, opacity: opacity)
    }

    static let dark = IslandPalette(
        isDark: true, fg: hex(0xF2F5F9), muted: hex(0x97A1AE), glass: hex(0x141820, 0.62), line: hex(0xFFFFFF, 0.10),
        edge: hex(0xFFFFFF, 0.14), accent: hex(0xA6E8D0), amber: hex(0xFFB54D), red: hex(0xFF6B5E), key: hex(0xFFFFFF, 0.08),
        shadow: hex(0x000000, 0.34))
    static let light = IslandPalette(
        isDark: false, fg: hex(0x0E1116), muted: hex(0x5A616B), glass: hex(0xFCFCFD, 0.72), line: hex(0x0C1424, 0.10),
        edge: hex(0x0C1424, 0.12), accent: hex(0x1C6A4E), amber: hex(0x9A5200), red: hex(0xC62F23), key: hex(0xFFFFFF),
        shadow: hex(0x141E32, 0.20))
}

/// Höhe von Text wie in der Insel gesetzt: Systemschrift, feste Zeilenhöhe (natürliche Zeile plus `IslandText.spacing`),
/// umbrochen auf `width`. Gleiche Regeln wie `Text(...).lineSpacing(...)` in SwiftUI (beide über Core Text).
enum IslandText {
    static func font(_ size: Double, weight: NSFont.Weight = .regular) -> NSFont { .systemFont(ofSize: size, weight: weight) }

    /// Natürliche Zeilenhöhe der Schrift.
    static func natural(_ font: NSFont) -> Double { Double(font.ascender - font.descender + font.leading) }

    /// Abstand zwischen den Zeilen, damit eine Zeile `lineHeight` hoch ist.
    static func spacing(size: Double, lineHeight: Double, weight: NSFont.Weight = .regular) -> Double {
        max(0, lineHeight - natural(font(size, weight: weight)))
    }

    /// Zeilen des umbrochenen Texts; leer: 0.
    static func lines(_ text: String, size: Double, width: Double, weight: NSFont.Weight = .regular) -> Int {
        guard !text.isEmpty else { return 0 }
        let f = font(size, weight: weight)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        let s = NSAttributedString(string: text, attributes: [.font: f, .paragraphStyle: style])
        let r = s.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                               options: [.usesLineFragmentOrigin, .usesFontLeading])
        return max(1, Int((Double(r.height) / natural(f)).rounded()))
    }

    /// Höhe des gesetzten Texts (ganze Zeilen × Zeilenhöhe); leer: 0.
    static func height(_ text: String, size: Double, lineHeight: Double, width: Double, weight: NSFont.Weight = .regular) -> Double {
        Double(lines(text, size: size, width: width, weight: weight)) * lineHeight
    }
}
