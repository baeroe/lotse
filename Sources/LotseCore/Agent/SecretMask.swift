import Foundation

/// Schwärzt eingesetzte MCP-Geheimnisse in dem, was Lotse speichert und protokolliert.
public enum SecretMask {
    /// Eingesetzte MCP-Geheimnisse (Werte aus Schlüsselbund und Umgebung): exakt, wie sie in mcp.json eingesetzt wurden.
    /// Für Verlauf und Messprotokoll.
    public static func redact(_ text: String, values: [String]) -> String {
        values.reduce(text) { $0.replacingOccurrences(of: $1, with: "***") }
    }

    private static let query = try! NSRegularExpression(pattern: #"(https?:(?:\\?/){2}(?:[^\s"'<>?#\\]|\\/)*)\?(?:[^\s"'<>#\\]|\\/)*"#,
                                                         options: [.caseInsensitive])

    /// Query-Strings von http(s)-Adressen als `?***` (signierte Adressen tragen dort Signatur und Ablauf), auch
    /// JSON-kodiert mit `\/`. Fürs Messprotokoll.
    public static func maskQueries(_ text: String) -> String {
        guard text.contains("?") else { return text }
        return query.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1?***")
    }
}
