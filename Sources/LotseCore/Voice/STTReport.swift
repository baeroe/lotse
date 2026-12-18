import Foundation

/// Ergebnis einer Probe mit einer Engine im Prüfstand der Spracherkennung.
public struct STTResult: Codable, Equatable, Sendable {
    public var sample: String
    public var language: String
    public var engine: String
    public var expected: String
    public var heard: String
    /// Fehler der Engine (dann ist `heard` leer und zählt als ganz falsch).
    public var error: String?
    /// Dauer der Erkennung in Millisekunden (Apple: Datei ganz analysiert; Endpunkt: Anfrage bis Antwort).
    public var ms: Int
    /// Wörter im Sollwert und Fehler (Ersetzen, Auslassen, Einfügen), normalisiert (`STTScore.tokens`).
    public var words: Int
    public var errors: Int
    /// Fachbegriffe im Sollwert und die davon nicht erkannten.
    public var terms: [String]
    public var missed: [String]

    public init(sample: STTSample, engine: String, heard: String, error: String? = nil, ms: Int, terms: [String]) {
        self.sample = sample.name
        language = sample.language
        self.engine = engine
        expected = sample.expected
        self.heard = heard
        self.error = error
        self.ms = ms
        let e = STTScore.tokens(sample.expected)
        words = e.count
        errors = STTScore.errors(expected: e, heard: STTScore.tokens(heard))
        let wanted = STTScore.terms(terms, in: sample.expected)
        self.terms = wanted
        missed = wanted.filter { !STTScore.hit($0, in: heard) }
    }

    public var wer: Double { words == 0 ? 0 : Double(errors) / Double(words) }
}

/// Zusammenfassung je Engine.
public struct STTEngineSummary: Codable, Equatable, Sendable {
    public var engine: String
    public var samples: Int
    public var failures: Int
    /// Wortfehlerrate über alle Proben (Fehler / Sollwörter, nicht der Mittelwert je Satz).
    public var wer: Double
    /// Wortfehlerrate je Sprache.
    public var werByLanguage: [String: Double]
    public var terms: Int
    public var hits: Int
    public var medianMs: Int
    public var p90Ms: Int
    /// Proben ohne einen einzigen Fehler.
    public var exact: Int
}

public enum STTReport {
    public static func summarize(_ results: [STTResult], engines: [String]) -> [STTEngineSummary] {
        engines.compactMap { engine in
            let r = results.filter { $0.engine == engine }
            guard !r.isEmpty else { return nil }
            func rate(_ part: [STTResult]) -> Double {
                let words = part.reduce(0) { $0 + $1.words }
                return words == 0 ? 0 : Double(part.reduce(0) { $0 + $1.errors }) / Double(words)
            }
            let languages = Set(r.map(\.language))
            let ok = r.filter { $0.error == nil }.map(\.ms)
            return STTEngineSummary(
                engine: engine, samples: r.count, failures: r.count - ok.count, wer: rate(r),
                werByLanguage: Dictionary(uniqueKeysWithValues: languages.map { l in (l, rate(r.filter { $0.language == l })) }),
                terms: r.reduce(0) { $0 + $1.terms.count }, hits: r.reduce(0) { $0 + $1.terms.count - $1.missed.count },
                medianMs: percentile(ok, 0.5), p90Ms: percentile(ok, 0.9), exact: r.filter { $0.errors == 0 && $0.error == nil }.count)
        }
    }

    /// Nächster Rang (`p` 0…1); 0 ohne Werte.
    public static func percentile(_ values: [Int], _ p: Double) -> Int {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let rank = Int((p * Double(sorted.count)).rounded(.up))
        return sorted[min(sorted.count, max(1, rank)) - 1]
    }

    /// `summary.md`: Kopfzeilen (`header`), Tabelle je Engine, verfehlte Begriffe, Tabelle je Probe.
    public static func markdown(_ results: [STTResult], engines: [String], header: [String]) -> String {
        let summaries = summarize(results, engines: engines)
        let languages = Array(Set(results.map(\.language))).sorted { ($0 == "de" ? "" : $0) < ($1 == "de" ? "" : $1) }
        var out = "# Prüfstand Spracherkennung\n\n" + header.map { "- \($0)\n" }.joined() + "\n"
        let langCols = languages.count > 1 ? languages.map { " WER \($0) |" }.joined() : ""
        out += "| Engine | WER |\(langCols) fehlerfrei | Fachbegriffe | Median | p90 | Fehler |\n"
        out += "|---|---|" + String(repeating: "---|", count: languages.count > 1 ? languages.count : 0) + "---|---|---|---|---|\n"
        for s in summaries {
            let perLang = languages.count > 1 ? languages.map { " \(percent(s.werByLanguage[$0] ?? 0)) |" }.joined() : ""
            let terms = s.terms == 0 ? "–" : "\(s.hits)/\(s.terms) (\(percent(Double(s.hits) / Double(s.terms))))"
            out += "| \(s.engine) | \(percent(s.wer)) |\(perLang) \(s.exact)/\(s.samples) | \(terms) | \(s.medianMs) ms | \(s.p90Ms) ms | \(s.failures) |\n"
        }
        out += "\nWER: Fehler (Ersetzen, Auslassen, Einfügen) je Sollwort über alle Proben, normalisiert (klein, ohne Satzzeichen, "
        out += "Zahlwörter als Ziffern). Fachbegriffe: Begriffe aus words.md, die im Sollwert stehen und im Erkannten vorkommen.\n"

        let missedLines = summaries.compactMap { s -> String? in
            let missed = results.filter { $0.engine == s.engine }.flatMap(\.missed)
            guard !missed.isEmpty else { return nil }
            var counts: [String: Int] = [:]
            for m in missed { counts[m, default: 0] += 1 }
            let list = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .map { $0.value > 1 ? "\($0.key) (\($0.value)×)" : $0.key }
            return "- \(s.engine): \(list.joined(separator: ", "))"
        }
        if !missedLines.isEmpty { out += "\n## Verfehlte Fachbegriffe\n\n" + missedLines.joined(separator: "\n") + "\n" }

        out += "\n## Je Probe\n\n| Probe | Engine | WER | Begriffe | ms | Erkannt |\n|---|---|---|---|---|---|\n"
        let order = Dictionary(uniqueKeysWithValues: engines.enumerated().map { ($1, $0) })
        let sorted = results.sorted { ($0.sample, order[$0.engine] ?? 0) < ($1.sample, order[$1.engine] ?? 0) }
        var lastSample = ""
        for r in sorted {
            if r.sample != lastSample {
                out += "| **\(cell(r.sample))** | Soll | | | | \(cell(r.expected)) |\n"
                lastSample = r.sample
            }
            let terms = r.terms.isEmpty ? "" : "\(r.terms.count - r.missed.count)/\(r.terms.count)"
            let heard = r.error.map { "Fehler: \($0)" } ?? r.heard
            out += "| | \(r.engine) | \(percent(r.wer)) | \(terms) | \(r.ms) | \(cell(heard)) |\n"
        }
        return out
    }

    static func percent(_ v: Double) -> String { String(format: "%.1f %%", v * 100) }

    private static func cell(_ s: String) -> String {
        s.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
    }
}
