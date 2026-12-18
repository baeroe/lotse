import Foundation
import LotseCore
import Testing
@testable import LotseBench

/// Cloud-Modelle im Prüfstand: nur mit Schlüssel, ohne Laden/Aufwärmen, mit Kostenschätzung; nie echte Anfragen.
struct CloudBenchTests {
    @Test func pricingPerRequest() throws {
        // Haiku 5.5: 1000 ungecacht × 0,10 + 14 000 gelesen × 0,01 + 1000 geschrieben × 0,125 + 50 aus × 0,50 (je Mio.).
        let haiku = try #require(Pricing.cost(model: "anthropic/claude-haiku-5-5", stats: ChatStats(
            promptTokens: 16_000, cachedPromptTokens: 14_000, outputTokens: 50, cacheWriteTokens: 1_000)))
        #expect(abs(haiku - (1000 * 0.10 + 14_000 * 0.01 + 1000 * 0.125 + 50 * 0.50) / 1e6) < 1e-12)
        // Über 100K Prompt-Tokens gilt bei Haiku der teurere Tarif für die ganze Anfrage.
        let long = try #require(Pricing.cost(model: "anthropic/claude-haiku-5-5", stats: ChatStats(promptTokens: 200_000, outputTokens: 0)))
        #expect(abs(long - 200_000 * 0.50 / 1e6) < 1e-12)
        let sonnet = try #require(Pricing.cost(model: "anthropic/claude-sonnet-5-5", stats: ChatStats(promptTokens: 1_000_000, cachedPromptTokens: 1_000_000)))
        #expect(abs(sonnet - 0.10) < 1e-12)
        // GPT-6: Schreiben in den Cache 1,25× der Eingabe (gpt-6.1-terra: 1000 × 1 + 8000 × 0,05 + 1000 × 1,25 + 100 × 5).
        let terra = try #require(Pricing.cost(model: "openai/gpt-6.1-terra", stats: ChatStats(
            promptTokens: 10_000, cachedPromptTokens: 8_000, outputTokens: 100, cacheWriteTokens: 1_000)))
        #expect(abs(terra - (1000 * 1 + 8000 * 0.05 + 1000 * 1.25 + 100 * 5) / 1e6) < 1e-12)
        #expect(Pricing.cost(model: "qwen4-128k", stats: ChatStats(promptTokens: 1000)) == nil)
        #expect(Pricing.cost(model: "openai/unbekannt", stats: ChatStats(promptTokens: 1000)) == nil)
        // Jedes bekannte Cloud-Modell hat einen Preis.
        for p in ModelProvider.allCases where p.isCloud {
            for id in p.knownModels { #expect(Pricing.table[ModelSelection(provider: p, id: id).qualified] != nil, "\(id)") }
        }
    }

    /// Ohne `--models` nur Ollama (Cloud kostet Geld); genannt laufen auch Cloud-Modelle, unbekannte mit Stufe Niedrig.
    @Test func cloudModelsOnlyWhenNamed() {
        let all = [ModelEntry(name: "q", model: "qwen4-128k", think: ["Niedrig"], default: true),
                   ModelEntry(name: "claude-haiku-5-5", model: "anthropic/claude-haiku-5-5", think: ["Niedrig", "Aus"])]
        var o = BenchMain.Options()
        #expect(BenchMain.select(all, o) == [all[0]])
        o.models = ["claude-haiku-5-5", "openai/gpt-6.2-sol"]
        #expect(BenchMain.select(all, o) == [all[1], ModelEntry(name: "openai/gpt-6.2-sol", model: "openai/gpt-6.2-sol", think: ["Niedrig"])])
        o.models = ["anthropic/claude-haiku-5-5"]
        #expect(BenchMain.select(all, o) == [all[1]])
        // Ohne Präfix erkannt; eine ausdrücklich genannte Stufe fällt nicht still weg.
        o.models = ["gpt-6-sol", "claude-haiku-5-5"]
        o.think = ["Hoch"]
        #expect(BenchMain.select(all, o) == [ModelEntry(name: "gpt-6-sol", model: "openai/gpt-6-sol", think: ["Hoch"]),
                                             ModelEntry(name: "claude-haiku-5-5", model: "anthropic/claude-haiku-5-5", think: ["Hoch"])])
        o.models = []
        #expect(BenchMain.select(all, o).isEmpty) // ohne MODELS filtert THINK weiter
        #expect(BenchMain.cloudPrefixed("qwen4-128k") == "qwen4-128k" && BenchMain.cloudPrefixed("gemini-4-neon") == "google/gemini-4-neon")
        o = BenchMain.Options()
        o.eval = true
        #expect(BenchMain.select(all, o).map(\.model) == ["qwen4-128k"])
    }

    @Test func modelsFileHasCloudEntriesAndLocalDefault() throws {
        let entries = try ModelEntry.load(Data(contentsOf: evalDirectory.appendingPathComponent("models.json")))
        #expect(entries.first { $0.default == true }?.model == "qwen4-128k")
        let cloud = entries.filter { ModelSelection.parse($0.model).provider.isCloud }
        #expect(Set(cloud.map { ModelSelection.parse($0.model).provider }) == [.anthropic, .openai, .google])
        for e in cloud { #expect(Pricing.table[e.model] != nil, "\(e.model)") }
    }

    @Test func keysPreferEnvironment() {
        let keys = BenchKeys(environment: ["ANTHROPIC_API_KEY": " env-key ", "OPENAI_API_KEY": ""],
                             keychain: { $0 == "OPENAI_API_KEY" ? "chain-key" : nil })
        #expect(keys.key(.anthropic) == "env-key")
        #expect(keys.key(.openai) == "chain-key")
        #expect(keys.key(.google) == nil)
        #expect(keys.key(.ollama) == nil)
    }

    /// Ohne Schlüssel übersprungen (ohne Ollama zu fragen); mit Schlüssel ohne Laden und Aufwärmen, mit Kosten; der
    /// Schlüssel steht nirgends in den Ergebnissen.
    @Test func cloudRunSkipsWithoutKeyAndCostsWithKey() async throws {
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-bench-cloud-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: sandbox) }
        struct NoOllama: ModelHost {
            func installed() async throws -> [String] { Issue.record("Ollama gefragt"); return [] }
            func loaded() async throws -> [String] { [] }
            func capabilities(of model: String) async throws -> [String]? { nil }
        }
        let usage = ChatStats(promptTokens: 16_000, cachedPromptTokens: 15_000, outputTokens: 30, evalMs: 800, cacheWriteTokens: 500)
        let llm = ScriptedLLM { req in
            #expect(req.options["num_predict"] == nil) // kein Aufwärmen
            return [.text("Das kann ich nicht."), .done(usage)]
        }
        var scenario = Scenario(id: "frage", prompt: "Wie spät ist es?")
        scenario.turns[0].answer = AnswerRules(mustMatch: ["kann"])
        let plan = BenchPlan(
            models: [ModelEntry(name: "haiku", model: "anthropic/claude-haiku-5-5", think: ["Niedrig"]),
                     ModelEntry(name: "sol", model: "openai/gpt-6.2-sol", think: ["Niedrig"])],
            scenarios: [scenario], runs: 1, instructions: "", servers: [], screenshot: Data([0x89]), sandbox: sandbox)
        let key = "sk-ant-SECRET"
        let lines = Lines()
        let results = await BenchRunner(llm: llm, host: NoOllama(), plan: plan,
                                        progress: { lines.add($0) },
                                        keys: { $0 == .anthropic ? key : nil }).run()
        #expect(results.models.map(\.skipped) == [nil, "kein API-Schlüssel (OPENAI_API_KEY in der Umgebung oder im Schlüsselbund)"])
        #expect(results.models.map(\.provider) == ["anthropic", "openai"])
        #expect(llm.preloads.isEmpty)
        #expect(llm.requests.map(\.model) == ["anthropic/claude-haiku-5-5"])
        let r = try #require(results.results.first)
        #expect(r.status == .passed && r.cacheWriteTokens == 500)
        #expect(r.costUSD == Pricing.cost(model: "anthropic/claude-haiku-5-5", stats: usage))
        let encoded = String(decoding: try JSONEncoder().encode(results), as: UTF8.self) + Summary.markdown(results) + lines.all.joined()
        #expect(!encoded.contains(key))
        #expect(Summary.markdown(results).contains("Übersprungen: sol (openai/gpt-6.2-sol): kein API-Schlüssel"))
    }

    /// Störungen des Anbieters (Schlüssel abgelehnt, Kontingent) zählen nicht als Fehler des Modells, Ablehnungen schon.
    @Test func cloudHostErrors() {
        #expect(MeteredLLM.isHostError(.cloud(.anthropic, .unauthorized(401))))
        #expect(MeteredLLM.isHostError(.cloud(.google, .rateLimited)))
        #expect(MeteredLLM.isHostError(.cloud(.openai, .quotaExceeded)))
        #expect(MeteredLLM.isHostError(.cloud(.openai, .missingKey)))
        #expect(!MeteredLLM.isHostError(.cloud(.anthropic, .refused)))
        #expect(!MeteredLLM.isHostError(.cloud(.openai, .http(400, "x"))))
        #expect(MeteredLLM.describe(.cloud(.anthropic, .overloaded)) == "Anthropic: überlastet (HTTP 503/529), auch nach Wiederholungen")
        #expect(MeteredLLM.describe(.cloud(.openai, .unauthorized(401))) == "OpenAI: Schlüssel abgelehnt (HTTP 401)")
        #expect(MeteredLLM.describe(.cloud(.openai, .quotaExceeded)) == "OpenAI: Kontingent erschöpft (HTTP 429 insufficient_quota)")
        // Abbrechen: Schlüssel, Kontingent, Modell, HTTP-Fehler vor der ersten Antwort; nie bei Rate-Limit/Überlastung.
        #expect(MeteredLLM.abortsGroup(.unauthorized(401), anyAnswered: true) && MeteredLLM.abortsGroup(.quotaExceeded, anyAnswered: true))
        #expect(MeteredLLM.abortsGroup(.http(400, "x"), anyAnswered: false) && !MeteredLLM.abortsGroup(.http(400, "x"), anyAnswered: true))
        #expect(!MeteredLLM.abortsGroup(.rateLimited, anyAnswered: false) && !MeteredLLM.abortsGroup(.overloaded, anyAnswered: false))
    }

    /// Schlüssel abgelehnt: die Gruppe endet nach dem ersten Szenario, mit einer Zeile in Ausgabe und summary.md;
    /// Rate-Limit dagegen läuft weiter (je Szenario eine Störung).
    @Test func rejectedKeyAbortsTheGroup() async throws {
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-bench-abort-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let llm = FailingLLM { req in
            req.model.hasPrefix("openai/") ? LLMError.cloud(.openai, .unauthorized(401)) : LLMError.cloud(.google, .rateLimited)
        }
        let scenarios = ["a", "b", "c"].map { Scenario(id: $0, prompt: "x") }
        let plan = BenchPlan(
            models: [ModelEntry(name: "sol", model: "openai/gpt-6.2-sol", think: ["Niedrig", "Aus"]),
                     ModelEntry(name: "hydrogen", model: "google/gemini-4-hydrogen", think: ["Niedrig"])],
            scenarios: scenarios, runs: 1, instructions: "", servers: [], screenshot: Data([0x89]), sandbox: sandbox)
        let lines = Lines()
        let results = await BenchRunner(llm: llm, host: FakeHost(installedModels: []), plan: plan, progress: { lines.add($0) },
                                        keys: { _ in "k" }).run()
        let reason = "abgebrochen nach 1 Szenario-Lauf: OpenAI: Schlüssel abgelehnt (HTTP 401)"
        #expect(results.models.map(\.aborted) == [reason, nil])
        #expect(results.results.filter { $0.model == "sol" }.count == 1)
        #expect(results.results.filter { $0.model == "hydrogen" }.map(\.status) == [.hostError, .hostError, .hostError])
        #expect(lines.all.contains("sol: \(reason)"))
        let summary = Summary.markdown(results)
        #expect(summary.contains("Abgebrochen: sol (openai/gpt-6.2-sol): \(reason)"))
        #expect(summary.contains("| sol | Niedrig |") && !summary.contains("| sol | Aus |"))
        #expect(summary.contains("Google: Rate-Limit (HTTP 429), auch nach Wiederholungen"))
    }
}

/// Jede Anfrage scheitert mit dem Fehler, den `fail` für sie nennt.
private struct FailingLLM: LLMClient {
    let fail: @Sendable (ChatRequest) -> LLMError
    func chat(_ request: ChatRequest) -> AsyncThrowingStream<ChatChunk, Error> {
        AsyncThrowingStream { $0.finish(throwing: fail(request)) }
    }
    func listModels() async throws -> [String] { [] }
    func preload(model: String, keepAlive: String) async throws {}
}

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ s: String) { lock.withLock { items.append(s) } }
    var all: [String] { lock.withLock { items } }
}
