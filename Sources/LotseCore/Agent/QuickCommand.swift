import Foundation

/// Befehle, die ohne Modell laufen (Design-Nachtrag Meldungen, Schritt 2). Bewusst nur eins: „öffne <App>“ in allen fünf
/// Sprachen. Alles, was nicht genau so aussieht (Adressen, Sätze, Fragen), geht ans Modell.
public enum QuickCommand: Equatable, Sendable {
    case openApp(String)

    static let verbs: Set<String> = ["öffne", "öffnen", "starte", "open", "launch", "start", "ouvre", "lance", "apri", "avvia", "abre"]
    /// Füllwörter davor und danach.
    static let fillers: Set<String> = ["bitte", "mal", "please", "stp", "svp", "per", "favore", "por", "favor"]
    static let articles: Set<String> = ["den", "die", "das", "the", "le", "la", "les", "il", "lo", "el"]
    static let appWords: Set<String> = ["app", "application", "applicazione", "aplicación", "programm"]
    /// Längster Name in Wörtern; mehr ist ein Satz, kein App-Name.
    static let maxWords = 4

    public static func parse(_ text: String) -> QuickCommand? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = t.last, ".!…".contains(last) { t.removeLast() }
        var words = t.split(whereSeparator: \.isWhitespace).map(String.init)
        func lower(_ w: String) -> String { w.lowercased() }
        while let first = words.first, fillers.contains(lower(first)) { words.removeFirst() }
        guard let verb = words.first, verbs.contains(lower(verb)) else { return nil }
        words.removeFirst()
        while let last = words.last, fillers.contains(lower(last)) { words.removeLast() }
        while let first = words.first, fillers.contains(lower(first)) { words.removeFirst() }
        // Artikel und „App“ nur, wenn danach noch ein Name kommt; „l’app“/„l'Inventaire“ hängen am Wort.
        if words.count > 1, articles.contains(lower(words[0])) { words.removeFirst() }
        if let first = words.first, let r = first.range(of: #"^[lL][’']"#, options: .regularExpression), first.count > 2 {
            words[0] = String(first[r.upperBound...])
        }
        if words.count > 1, appWords.contains(lower(words[0])) { words.removeFirst() }
        let name = words.joined(separator: " ")
        guard !words.isEmpty, words.count <= maxWords, name.count <= 60, OpenTools.isValidAppName(name), !name.contains("."),
              !name.contains("?"), !(words.count == 1 && (articles.contains(lower(name)) || appWords.contains(lower(name)))) else { return nil }
        return .openApp(name)
    }
}
