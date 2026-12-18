import Foundation

/// Eine App, die `open` starten kann: `name` ist der Name des Bündels ohne `.app` (damit wird geöffnet), `aliases` weitere
/// Namen, unter denen man sie kennt (angezeigter, lokalisierter Name wie „Notizen“ für Notes.app).
public struct AppCandidate: Equatable, Sendable {
    public var name: String
    public var aliases: [String]
    public init(name: String, aliases: [String] = []) { self.name = name; self.aliases = aliases }
}

/// Ergebnis der Namensauflösung für `open`.
public enum AppResolution: Equatable, Sendable {
    /// Genau eine App passt; der Name zum Öffnen.
    case found(String)
    /// Mehrere passen gleich gut (sortiert).
    case ambiguous([String])
    /// Keine passt; ähnliche Namen für „Did you mean …?“ (höchstens drei).
    case notFound(suggestions: [String])
}

/// Gesprochene App-Namen auflösen („chrome“ → Google Chrome, „vs code“ → Visual Studio Code, „Safary“ → Safari). Stufen der
/// Reihe nach; die erste Stufe mit Treffern entscheidet: exakt → ohne Groß-/Kleinschreibung, Akzente und Satzzeichen →
/// Kurzform (letzte Wörter des Namens, feste Liste) → Editierdistanz. Nur unter den übergebenen Kandidaten, nie Spotlight.
public enum AppNameMatch {
    /// Bekannte Kurzformen, die keine Wortendung des Namens sind (normalisiert → Name).
    static let shortForms: [String: String] = ["vscode": "Visual Studio Code", "vsc": "Visual Studio Code"]

    public static func resolve(_ spoken: String, among candidates: [AppCandidate]) -> AppResolution {
        let s = normalized(spoken)
        guard !s.isEmpty else { return .notFound(suggestions: []) }
        if let exact = candidates.first(where: { $0.name == spoken }) { return .found(exact.name) }
        let names = candidates.map { c in (c.name, ([c.name] + c.aliases).map(normalized).filter { !$0.isEmpty }) }
        func decide(_ hits: [String]) -> AppResolution? {
            let unique = Array(Set(hits)).sorted()
            return unique.isEmpty ? nil : unique.count == 1 ? .found(unique[0]) : .ambiguous(unique)
        }
        if let r = decide(names.filter { $0.1.contains(s) }.map(\.0)) { return r }
        let short = candidates.map { c in (c.name, ([c.name] + c.aliases).flatMap(tails)) }
        var shortHits = short.filter { $0.1.contains(s) }.map(\.0)
        if let target = shortForms[s], candidates.contains(where: { $0.name == target }) { shortHits.append(target) }
        if let r = decide(shortHits) { return r }
        let allowed = s.count <= 4 ? 0 : s.count <= 8 ? 1 : 2
        let scored = zip(names, short).map { (n, t) in (n.0, (n.1 + t.1).map { distance(s, $0) }.min() ?? Int.max) }
        if allowed > 0, let best = scored.map(\.1).min(), best <= allowed, let r = decide(scored.filter { $0.1 == best }.map(\.0)) {
            return r
        }
        let loose = max(2, s.count / 3)
        let suggestions = scored.filter { item in
            item.1 <= loose || (s.count >= 3 && (names.first { $0.0 == item.0 }?.1.contains { $0.contains(s) } ?? false))
        }
        .sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0 < $1.0 }
        .map(\.0)
        return .notFound(suggestions: Array(suggestions.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.prefix(3)))
    }

    /// Klein, ohne Akzente, nur Buchstaben und Ziffern: „VS Code“ = „vscode“.
    static func normalized(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    /// Wortendungen eines Namens: „Google Chrome“ → „chrome“; „Visual Studio Code“ → „studiocode“, „code“.
    static func tails(_ name: String) -> [String] {
        let words = name.split(whereSeparator: { $0.isWhitespace || $0 == "-" })
        guard words.count > 1 else { return [] }
        return (1..<words.count).map { normalized(words[$0...].joined()) }.filter { !$0.isEmpty }
    }

    /// Levenshtein-Distanz.
    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var previous = row[0]
            row[0] = i
            for j in 1...b.count {
                let current = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
                previous = current
            }
        }
        return row[b.count]
    }
}
