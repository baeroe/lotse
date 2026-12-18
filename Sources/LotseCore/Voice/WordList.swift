import Foundation

/// Eigene Wörter für die Spracherkennung (`~/.lotse/words.md`): Begriffe, die keine echten Wörter sind (Projekt-Keys, Namen),
/// und Ersetzungen für das, was die Erkennung daraus macht. Format: eine Zeile je Eintrag, leere Zeilen und `#…` zählen nicht;
/// `Begriff` oder `gehört → gewollt` (auch `->`). Die Begriffe (samt jedem `gewollt`) gehen als Hinweis an die Erkennung,
/// die Ersetzungen gelten danach für den Text (`apply`). Anleitung: docs/voice.md.
public struct WordList: Equatable, Sendable {
    public struct Replacement: Equatable, Sendable {
        /// Gehört (NFC, Leerraum zu je einem Leerzeichen zusammengezogen).
        public let heard: String
        public let wanted: String
    }

    /// Nicht übernommene Zeilen, für den Hinweis im Reiter.
    public enum Problem: Error, Equatable, Sendable {
        /// Vor oder nach dem Pfeil steht nichts.
        case emptySide(line: Int)
        case severalArrows(line: Int)
        /// Vor dem Pfeil steht kein Buchstabe und keine Ziffer.
        case noWord(line: Int)
        /// Mehr als `maxEntries` Einträge; so viele blieben unbeachtet.
        case tooMany(ignored: Int)
        /// Die Datei ist kein UTF-8-Text.
        case notText

        public var message: String {
            switch self {
            case .emptySide(let line): L("Zeile %lld ignoriert: vor oder nach dem Pfeil fehlt etwas.", line)
            case .severalArrows(let line): L("Zeile %lld ignoriert: mehr als ein Pfeil.", line)
            case .noWord(let line): L("Zeile %lld ignoriert: vor dem Pfeil steht kein Wort.", line)
            case .tooMany(let ignored): L("Mehr als %lld Einträge: %lld ignoriert.", WordList.maxEntries, ignored)
            case .notText: L("words.md ist kein UTF-8-Text und wird ignoriert.")
            }
        }
    }

    /// Größere Dateien sind ungültig (wie `instructions.md`).
    public static let maxBytes = 64 * 1024
    public static let maxEntries = 1000
    /// Höchstlänge des `prompt` an einen Endpunkt (Whisper beachtet nur rund 224 Tokens).
    public static let maxPromptCharacters = 800

    /// Begriffe in Dateireihenfolge (Zeilen ohne Pfeil und jedes `gewollt`), ohne Doppelte.
    public private(set) var terms: [String] = []
    /// Ersetzungen, längstes `gehört` zuerst (bei gleicher Länge in Dateireihenfolge); ein `gehört` zählt nur einmal.
    public private(set) var replacements: [Replacement] = []
    public private(set) var problems: [Problem] = []
    private var matcher: Matcher?

    public init() {}

    /// Inhalt von words.md; nil (keine Datei, nichts bestätigt) ist eine leere Liste.
    public init(data: Data?) {
        guard let data else {
            self.init()
            return
        }
        guard let text = String(data: data, encoding: .utf8) else {
            self.init()
            problems = [.notText]
            return
        }
        self.init(text)
    }

    public init(_ text: String) {
        var entries = 0, ignored = 0
        var seenTerms = Set<String>(), seenHeard = Set<String>()
        var found: [Replacement] = []
        for (index, raw) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let parsed = Self.parse(line, number: index + 1)
            if case .failure(let p) = parsed {
                problems.append(p)
                continue
            }
            entries += 1
            guard entries <= Self.maxEntries else {
                ignored += 1
                continue
            }
            guard case .success(let (heard, wanted)) = parsed else { continue }
            if seenTerms.insert(wanted).inserted { terms.append(wanted) }
            guard let heard else { continue }
            let normalized = heard.split(whereSeparator: \.isWhitespace).joined(separator: " ").precomposedStringWithCanonicalMapping
            guard seenHeard.insert(normalized.lowercased()).inserted else { continue }
            found.append(Replacement(heard: normalized, wanted: wanted))
        }
        if ignored > 0 { problems.append(.tooMany(ignored: ignored)) }
        // Stabil sortiert: längstes zuerst, sonst Dateireihenfolge.
        replacements = found.enumerated().sorted { a, b in
            a.element.heard.count != b.element.heard.count ? a.element.heard.count > b.element.heard.count : a.offset < b.offset
        }.map(\.element)
        matcher = Matcher(replacements)
    }

    public static func == (a: WordList, b: WordList) -> Bool {
        a.terms == b.terms && a.replacements == b.replacements && a.problems == b.problems
    }

    public var isEmpty: Bool { terms.isEmpty }

    /// Eine Zeile: Begriff (`heard` nil) oder Ersetzung.
    private static func parse(_ line: String, number: Int) -> Result<(heard: String?, wanted: String), Problem> {
        let parts = line.replacingOccurrences(of: "->", with: "→").components(separatedBy: "→")
        switch parts.count {
        case 1:
            return .success((nil, line))
        case 2:
            let heard = parts[0].trimmingCharacters(in: .whitespaces), wanted = parts[1].trimmingCharacters(in: .whitespaces)
            guard !heard.isEmpty, !wanted.isEmpty else { return .failure(.emptySide(line: number)) }
            guard heard.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else {
                return .failure(.noWord(line: number))
            }
            return .success((heard, wanted))
        default:
            return .failure(.severalArrows(line: number))
        }
    }

    // MARK: Anwenden

    /// Ersetzt jedes `gehört` als ganzes Wort (davor und danach kein Buchstabe und keine Ziffer), ohne Groß-/Kleinschreibung,
    /// Leerraum darin beliebig. Ein Durchgang von links: an jeder Stelle gewinnt das längste `gehört`; Eingesetztes wird nicht
    /// noch einmal ersetzt. Der Text kommt in NFC zurück.
    public func apply(to text: String) -> String {
        guard let matcher, !text.isEmpty else { return text }
        return matcher.apply(text.precomposedStringWithCanonicalMapping, replacements)
    }

    // MARK: Hinweis an einen Endpunkt

    /// `prompt` für `/v1/audio/transcriptions`: Begriffe in Dateireihenfolge, mit Komma getrennt, höchstens
    /// `maxPromptCharacters` Zeichen; ein Begriff, der nicht mehr ganz passt, beendet die Liste.
    public var prompt: String { Self.prompt(terms) }

    public static func prompt(_ terms: [String]) -> String {
        var out = ""
        for term in terms {
            let next = out.isEmpty ? term : out + ", " + term
            guard next.count <= maxPromptCharacters else { break }
            out = next
        }
        return out
    }
}

/// Ein Ausdruck für alle Ersetzungen (je eine Gruppe, in der Reihenfolge der Liste). Unveränderlich nach dem Bau.
private final class Matcher: @unchecked Sendable {
    private let regex: NSRegularExpression

    init?(_ replacements: [WordList.Replacement]) {
        guard !replacements.isEmpty else { return nil }
        let alternatives = replacements.map { r in
            "(" + r.heard.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"\s+"#) + ")"
        }
        let word = #"[\p{L}\p{M}\p{N}]"#
        guard let regex = try? NSRegularExpression(pattern: "(?<!\(word))(?:" + alternatives.joined(separator: "|") + ")(?!\(word))",
                                                   options: [.caseInsensitive]) else { return nil }
        self.regex = regex
    }

    func apply(_ text: String, _ replacements: [WordList.Replacement]) -> String {
        let ns = text as NSString
        var out = ""
        var last = 0
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let group = (1..<m.numberOfRanges).first(where: { m.range(at: $0).location != NSNotFound }) else { continue }
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += replacements[group - 1].wanted
            last = m.range.location + m.range.length
        }
        guard last > 0 else { return text }
        return out + ns.substring(from: last)
    }
}
