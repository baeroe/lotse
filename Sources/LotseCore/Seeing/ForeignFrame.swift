import Foundation

/// Rahmen um fremden Text in Werkzeugergebnissen (Freiheit-Design A2):
///
///     ‹external source=mcp:daybook_get-mail id=7f3a9c›
///     …
///     ‹/external id=7f3a9c›
///
/// Der Inhalt kann keine Marke vortäuschen: `‹` und `›` werden darin zu `<` und `>`, also gibt es im Rahmen genau die zwei
/// eigenen Marken; die zufällige Kennung je Aufruf ist eine zweite Sicherung. Ob gefragt wird, entscheidet nie der Rahmen,
/// sondern die Marke des Zugs im `ToolExecutor`.
public enum ForeignFrame {
    static let open: Character = "\u{2039}"   // ‹
    static let close: Character = "\u{203A}"  // ›
    static let maxSource = 64

    public static func wrap(_ text: String, source: String, id: String) -> String {
        "\(open)external source=\(Self.source(source)) id=\(id)\(close)\n" + neutralized(text) + "\n\(open)/external id=\(id)\(close)"
    }

    /// Sechs zufällige Hex-Zeichen.
    public static func newID() -> String {
        var g = SystemRandomNumberGenerator()
        return String(format: "%06x", UInt32.random(in: 0...0xFF_FFFF, using: &g))
    }

    /// Nur `[A-Za-z0-9_.:-]`, anderes wird `_`; höchstens 64 Zeichen; leer wird „unknown“.
    static func source(_ raw: String) -> String {
        let cleaned = String(raw.prefix(maxSource).map { c -> Character in
            c.isASCII && (c.isLetter || c.isNumber || "_.:-".contains(c)) ? c : "_"
        })
        return cleaned.isEmpty ? "unknown" : cleaned
    }

    /// Inhalt eines gerahmten Texts ohne die Marken (Anzeige, Tests); ungerahmter Text bleibt, wie er ist.
    public static func unwrapped(_ text: String) -> String {
        guard text.hasPrefix(String(open) + "external "), let first = text.firstIndex(of: "\n"),
              let last = text.range(of: "\n" + String(open) + "/external id=", options: .backwards) else { return text }
        return String(text[text.index(after: first)..<last.lowerBound])
    }

    static func neutralized(_ text: String) -> String {
        String(text.map { $0 == open ? "<" : $0 == close ? ">" : $0 })
    }
}
