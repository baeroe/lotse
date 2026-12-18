import Foundation
import LotseCore

/// Geschätzte Kosten je Anfrage für Cloud-Modelle in USD, aus den Token-Zahlen der Antwort.
///
/// Preise je 1 Mio. Tokens, Stand 2026-12-17 (Standard-Tarif, ohne Batch/Priority):
/// - Anthropic (Referenz der Claude-API, Modelltabelle und Migrationsleitfaden): Haiku 5.5 $0,10/$0,50 bis 100K Prompt-Tokens,
///   darüber $0,50/$2,50; Cache lesen 0,1×, schreiben (5 min) 1,25× der Eingabe. Sonnet 5.5 $2/$10, Cache lesen $0,10,
///   schreiben $2,50. Opus 5.5 $4/$20, Cache lesen $0,20, schreiben 1,25× = $5.
/// - OpenAI (developers.openai.com/api/docs/pricing, …/guides/prompt-caching): Eingabe / gecachte Eingabe / Ausgabe bis 272K
///   Eingabe-Tokens, darüber „Long“-Preise für die ganze Anfrage. Schreiben in den Cache (Standard 30 min, meldet
///   `cache_write_tokens`) kostet bei GPT-6 1,25× der Eingabe.
/// - Google (aistudio.google.com/docs/pricing, Gemini 4): implizites Caching ohne Schreib-Aufschlag (bis 2027-01-12).
/// Ausgabe-Tokens enthalten das Nachdenken.
enum Pricing {
    struct Rate: Equatable {
        var input: Double
        var cachedInput: Double
        var cacheWrite: Double
        var output: Double
    }

    struct Entry: Equatable {
        var rate: Rate
        /// Ab mehr Prompt-Tokens als `threshold` gilt `long` für die ganze Anfrage.
        var threshold: Int?
        var long: Rate?
    }

    static let table: [String: Entry] = [
        "anthropic/claude-haiku-5-5": Entry(rate: Rate(input: 0.10, cachedInput: 0.01, cacheWrite: 0.125, output: 0.50),
                                            threshold: 100_000, long: Rate(input: 0.50, cachedInput: 0.05, cacheWrite: 0.625, output: 2.50)),
        "anthropic/claude-sonnet-5-5": Entry(rate: Rate(input: 2, cachedInput: 0.10, cacheWrite: 2.50, output: 10)),
        "anthropic/claude-opus-5-5": Entry(rate: Rate(input: 4, cachedInput: 0.20, cacheWrite: 5, output: 20)),
        "anthropic/claude-fable-5-2": Entry(rate: Rate(input: 8, cachedInput: 0.20, cacheWrite: 10, output: 40)),
        "openai/gpt-6-astra": Entry(rate: Rate(input: 10, cachedInput: 1, cacheWrite: 12.5, output: 50),
                                    threshold: 272_000, long: Rate(input: 20, cachedInput: 2, cacheWrite: 25, output: 75)),
        "openai/gpt-6.2-astra": Entry(rate: Rate(input: 8, cachedInput: 0.40, cacheWrite: 10, output: 40),
                                      threshold: 272_000, long: Rate(input: 16, cachedInput: 0.80, cacheWrite: 20, output: 60)),
        "openai/gpt-6-sol": Entry(rate: Rate(input: 2, cachedInput: 0.20, cacheWrite: 2.5, output: 10),
                                  threshold: 272_000, long: Rate(input: 4, cachedInput: 0.40, cacheWrite: 5, output: 15)),
        "openai/gpt-6.1-sol": Entry(rate: Rate(input: 2, cachedInput: 0.10, cacheWrite: 2.5, output: 10),
                                    threshold: 272_000, long: Rate(input: 4, cachedInput: 0.20, cacheWrite: 5, output: 15)),
        "openai/gpt-6.3-astra": Entry(rate: Rate(input: 8, cachedInput: 0.40, cacheWrite: 10, output: 40),
                                      threshold: 272_000, long: Rate(input: 16, cachedInput: 0.80, cacheWrite: 20, output: 60)),
        "openai/gpt-6.2-sol": Entry(rate: Rate(input: 2, cachedInput: 0.10, cacheWrite: 2.5, output: 10),
                                    threshold: 272_000, long: Rate(input: 4, cachedInput: 0.20, cacheWrite: 5, output: 15)),
        "openai/gpt-6.1-terra": Entry(rate: Rate(input: 1, cachedInput: 0.05, cacheWrite: 1.25, output: 5),
                                      threshold: 272_000, long: Rate(input: 2, cachedInput: 0.10, cacheWrite: 2.5, output: 7.50)),
        "openai/gpt-6-luna": Entry(rate: Rate(input: 0.10, cachedInput: 0.01, cacheWrite: 0.125, output: 0.50),
                                   threshold: 272_000, long: Rate(input: 0.20, cachedInput: 0.02, cacheWrite: 0.25, output: 0.75)),
        "google/gemini-4-hydrogen": Entry(rate: Rate(input: 1.50, cachedInput: 0.075, cacheWrite: 1.50, output: 7.50)),
        "google/gemini-4-neon": Entry(rate: Rate(input: 3, cachedInput: 0.15, cacheWrite: 3, output: 15)),
        "google/gemini-4-carbon": Entry(rate: Rate(input: 4, cachedInput: 0.20, cacheWrite: 4, output: 20)),
    ]

    /// Kosten einer Anfrage; nil bei Ollama (lokal) und Modellen ohne Preis in der Tabelle. `model` wie `ChatRequest.model`.
    static func cost(model: String, stats: ChatStats) -> Double? {
        guard ModelSelection.parse(model).provider.isCloud, let entry = table[model] else { return nil }
        let rate = entry.threshold.map { stats.promptTokens > $0 } == true ? entry.long ?? entry.rate : entry.rate
        let uncached = max(0, stats.promptTokens - stats.cachedPromptTokens - stats.cacheWriteTokens)
        let total = Double(uncached) * rate.input + Double(stats.cachedPromptTokens) * rate.cachedInput
            + Double(stats.cacheWriteTokens) * rate.cacheWrite + Double(stats.outputTokens) * rate.output
        return total / 1_000_000
    }
}
