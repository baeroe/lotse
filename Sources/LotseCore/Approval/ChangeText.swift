import Foundation

/// Text für Bestätigungsfenster: nichts gekürzt, nichts Unsichtbares (eine eingeschleuste Anweisung muss zu sehen sein).
public enum ChangeText {
    /// Zeilenumbrüche vereinheitlicht: \r\n, \r, NEL, Zeilen- und Absatztrenner werden \n.
    public static func normalizedLines(_ s: String) -> [String] {
        var out = String.UnicodeScalarView()
        var lastCR = false
        for u in s.unicodeScalars {
            if u == "\n", lastCR { lastCR = false; continue }
            lastCR = u == "\r"
            switch u {
            case "\r", "\u{85}", "\u{2028}", "\u{2029}": out.append("\n")
            default: out.append(u)
            }
        }
        return String(out).components(separatedBy: "\n")
    }

    /// Wie ein Zeichen gilt, für Bestätigungsfenster, Prompt und Gedächtnis gleich.
    public enum Kind: Sendable { case plain, invisible, space }

    /// Unsichtbar: Steuer- und Formatzeichen (Bidi, Nullbreite), Variantenwähler, Hangul-Füller, Braille-Leerzeichen,
    /// Khmer-Vokalträger. Leerzeichen: jedes Leerzeichen außer U+0020 (NBSP, U+2000–200A, U+202F, U+205F, U+3000 …).
    /// Zeilenumbrüche und Tab sind Steuerzeichen; wer sie anders behandelt, prüft sie vorher.
    public static func kind(_ u: Unicode.Scalar) -> Kind {
        switch u.value {
        case 0x20: return .plain
        case 0xFE00...0xFE0F, 0xE0100...0xE01EF, 0x115F, 0x1160, 0x3164, 0xFFA0, 0x2800, 0x17B4, 0x17B5: return .invisible
        default:
            switch u.properties.generalCategory {
            case .control, .format: return .invisible
            case .spaceSeparator: return .space
            default: return .plain
            }
        }
    }

    /// Für Prompt und Werkzeug-Ergebnisse (eigene Anweisungen, Skills): Zeilentrenner werden \n, Tab und exotische
    /// Leerzeichen ein Leerzeichen, Unsichtbares fällt weg.
    public static func cleaned(_ text: String) -> String {
        normalizedLines(text).map { line in
            String(String.UnicodeScalarView(line.unicodeScalars.compactMap { u in
                if u == "\t" { return " " }
                switch kind(u) {
                case .plain: return u
                case .invisible: return nil
                case .space: return " "
                }
            }))
        }.joined(separator: "\n")
    }

    /// Tab als ␉, Unsichtbares als ⍰, exotische Leerzeichen als normales.
    public static func visible(_ line: String) -> String {
        var out = String.UnicodeScalarView()
        for u in line.unicodeScalars {
            if u == "\t" { out.append("␉"); continue }
            switch kind(u) {
            case .plain: out.append(u)
            case .invisible: out.append("⍰")
            case .space: out.append(" ")
            }
        }
        return String(out)
    }

    /// Zeilen, die von `old` zu `new` wegfallen („− “) oder dazukommen („+ “), in Reihenfolge; Unverändertes fehlt.
    /// Ohne alten Text der ganze neue Text ohne Marken.
    public static func diff(old: String, new: String) -> String {
        let a = old.isEmpty ? [] : normalizedLines(old).map(visible)
        let b = new.isEmpty ? [] : normalizedLines(new).map(visible)
        if a.isEmpty { return b.joined(separator: "\n") }
        // Längste gemeinsame Teilfolge (höchstens 4000 Zeichen je Seite, also wenige Zeilen).
        var lcs = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                lcs[i][j] = a[i] == b[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
            }
        }
        var out: [String] = []
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, a[i] == b[j] {
                i += 1; j += 1
            } else if j == b.count || (i < a.count && lcs[i + 1][j] >= lcs[i][j + 1]) {
                out.append("− " + a[i]); i += 1
            } else {
                out.append("+ " + b[j]); j += 1
            }
        }
        return out.joined(separator: "\n")
    }
}
