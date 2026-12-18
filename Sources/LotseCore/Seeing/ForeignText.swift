/// Fremder Text (Fenstertitel, Markierung, App-Namen) in einer Zeile für Modell, Insel und Protokoll.
public enum ForeignText {
    /// Steuerzeichen und Zeilenwechsel werden Leerzeichen, auf `limit` (80) Zeichen gekürzt, danach `\` und `"` maskiert,
    /// damit er keine eigenen Zeilen oder Anführungszeichen vortäuschen kann.
    public static func line(_ t: String, limit: Int = 80) -> String {
        let flat = String(t.map { c in
            c.unicodeScalars.contains { $0.properties.generalCategory == .control || $0.value == 0x2028 || $0.value == 0x2029 } ? " " : c
        })
        let cut = flat.count > limit ? flat.prefix(limit) + "…" : flat
        return cut.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}
