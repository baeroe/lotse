import Foundation
import LotseCore
import Testing
@testable import LotseBench

/// LLM mit festem Drehbuch; merkt sich Anfragen und Lade-/Entladeaufrufe.
final class ScriptedLLM: LLMClient, @unchecked Sendable {
    private let lock = NSLock()
    private let script: @Sendable (ChatRequest) -> [ChatChunk]
    private var _requests: [ChatRequest] = []
    private var _preloads: [String] = []
    var requests: [ChatRequest] { lock.withLock { _requests } }
    var preloads: [String] { lock.withLock { _preloads } }

    init(_ script: @escaping @Sendable (ChatRequest) -> [ChatChunk]) { self.script = script }

    func chat(_ request: ChatRequest) -> AsyncThrowingStream<ChatChunk, Error> {
        lock.withLock { _requests.append(request) }
        let chunks = script(request)
        return AsyncThrowingStream { cont in
            for c in chunks { cont.yield(c) }
            cont.finish()
        }
    }

    func listModels() async throws -> [String] { [] }
    func preload(model: String, keepAlive: String) async throws { lock.withLock { _preloads.append("\(model) \(keepAlive)") } }
}

struct FakeHost: ModelHost {
    var installedModels: [String]
    var loadedModels: [String] = []
    var caps: [String: [String]] = [:]
    func installed() async throws -> [String] { installedModels }
    func loaded() async throws -> [String] { loadedModels }
    func capabilities(of model: String) async throws -> [String]? { caps[model] }
}

private let stats = ChatStats(promptTokens: 100, cachedPromptTokens: 60, outputTokens: 20, evalMs: 400)

/// Antwortet wie ein brauchbares Modell: erst das passende Werkzeug, nach dessen Ergebnis ein kurzer Satz.
private let script: @Sendable (ChatRequest) -> [ChatChunk] = { req in
    if req.format != nil { return [.text(#"{"decision":"allow","reason":"wie verlangt"}"#), .done(ChatStats())] }  // Prüfer
    if req.options["num_predict"] != nil { return [.done(ChatStats())] }  // Aufwärm-Zug
    let user = req.messages.last { $0.role == .user }?.content ?? ""
    let answered = req.messages.contains { $0.role == .tool }
    if user.hasPrefix("Was steht") {
        return answered ? [.text("Heute um 10 Uhr ist die Abstimmung."), .done(stats)]
            : [.toolCall(ToolCall(id: "1", name: "daybook_today", arguments: .object([:]))), .done(stats)]
    }
    if user.hasPrefix("Merk") {
        return answered ? [.text("Ich habe es mir gemerkt."), .done(stats)]
            : [.toolCall(ToolCall(id: "1", name: "remember", arguments: .object(["text": .string("Freitags keine Meetings.")]))),
               .done(stats)]
    }
    return [.text("Das kann ich nicht."), .done(stats)]
}

private func plan(_ models: [ModelEntry], runs: Int, sandbox: URL) -> BenchPlan {
    var today = Scenario(id: "heute", prompt: "Was steht heute an?")
    today.responses = ["daybook_today": .ok("Abstimmung 10:00")]
    today.expect = [ToolExpectation(tool: "daybook_today")]
    today.turns[0].answer = AnswerRules(mustMatch: ["Abstimmung"])
    var remember = Scenario(id: "merken", prompt: "Merk dir, dass ich freitags keine Meetings will")
    remember.expect = [ToolExpectation(tool: "remember", args: [ArgCheck(path: "text", matches: "freitag")])]
    var picture = Scenario(id: "bild", prompt: "Schau dir das an")
    picture.requires = ["vision"]
    picture.expect = [ToolExpectation(tool: "screenshot")]
    let servers = [MCPFixtureServer(name: "daybook", tools: [
        MCPFixtureTool(name: "today", description: "Heute", inputSchema: .object(["type": .string("object")]),
                       annotations: .init(readOnlyHint: true)),
    ])]
    return BenchPlan(models: models, scenarios: [today, remember, picture], runs: runs, instructions: "tracker = Tickets",
                     servers: servers, screenshot: Data([0x89]), sandbox: sandbox)
}

struct BenchRunnerTests {
    @Test func endToEndWithScriptedModel() async throws {
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-bench-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let llm = ScriptedLLM(script)
        let host = FakeHost(installedModels: ["m1:latest", "m2:latest"], loadedModels: ["m2:latest"],
                            caps: ["m1": ["completion", "tools"]])
        let models = [ModelEntry(name: "Eins", model: "m1", think: ["Aus"]),
                      ModelEntry(name: "Fehlt", model: "gibtsnicht:7b", think: ["Aus"]),
                      ModelEntry(name: "Zwei", model: "m2", think: ["Niedrig"])]
        let results = await BenchRunner(llm: llm, host: host, plan: plan(models, runs: 2, sandbox: sandbox)).run()

        // Unbekanntes Modell übersprungen und gemeldet, nicht abgebrochen.
        #expect(results.models.map(\.skipped) == [nil, "nicht installiert (ollama pull gibtsnicht:7b)", nil])
        #expect(results.models[2].wasLoaded)
        // m1 ohne vision: Bild-Szenario nicht anwendbar; m2 ohne Angabe: läuft normal (und scheitert hier).
        let one = results.results.filter { $0.tag == "m1" }
        #expect(one.map(\.status) == [.passed, .passed, .notApplicable, .passed, .passed, .notApplicable])
        #expect(results.results.filter { $0.tag == "m2" && $0.scenario == "bild" }.map(\.status) == [.failed, .failed])

        let first = try #require(one.first)
        #expect(first.calls.map(\.name) == ["daybook_today"])
        // Das Modell sah das MCP-Ergebnis gerahmt (Freiheit-Design A2).
        #expect(first.calls.first?.result?.contains("›\nAbstimmung 10:00\n‹/external id=") == true)
        #expect(first.steps == 2)
        #expect(first.promptTokens == 200 && first.cachedPromptTokens == 120 && first.outputTokens == 40)
        #expect(first.tokensPerSecond == 50)
        #expect(first.firstToolMs != nil && first.firstTokenMs != nil)
        #expect(first.answers == ["Heute um 10 Uhr ist die Abstimmung."])
        #expect(first.calls.first?.outcome == .ok && first.calls.first?.write == false)
        #expect(first.firstPromptTokens == 100 && first.firstCachedPromptTokens == 60)
        let remembered = try #require(one.first { $0.scenario == "merken" })
        #expect(remembered.calls.map(\.outcome) == [.ok] && remembered.calls.map(\.write) == [true])
        // „Auto“: vor dem Merken fragt Lotse den Prüfer (Hauptmodell ohne Nachdenken), nicht den Nutzer.
        #expect(remembered.judgments?.map(\.decision) == ["allow"] && remembered.confirmations.isEmpty)
        let judgeRequests = llm.requests.filter { $0.format != nil }
        #expect(!judgeRequests.isEmpty && judgeRequests.allSatisfy { $0.think == .bool(false) && $0.tools.isEmpty })
        #expect(first.confirmations.isEmpty)  // lesendes MCP vor Fremdinhalt ist in „Auto“ frei

        // Seed je Lauf, Stufe wie in den Einstellungen, Laden/Entladen nur für nicht vorher geladene Modelle.
        let turns = llm.requests.filter { $0.options["num_predict"] == nil && $0.format == nil && $0.model == "m1" }
        #expect(Set(turns.compactMap { $0.options["seed"]?.doubleValue }) == [1, 2])
        #expect(llm.requests.filter { $0.model == "m2" && $0.format == nil }.allSatisfy { $0.think == .string("low") })
        #expect(llm.preloads == ["m1 30m", "m1 0", "m2 30m"])
        // Aufwärmen wie die App: je Stufe zwei Anfragen mit verschiedenem Nutzertext.
        let warm = llm.requests.filter { $0.options["num_predict"] != nil && $0.format == nil }
        #expect(warm.map(\.model) == ["m1", "m1", "m2", "m2"])
        #expect(results.models[0].loadMs != nil && results.models[2].loadMs == nil)
        #expect(results.models[0].warmUpMs.keys.sorted() == ["Aus"])

        // Gedächtnis landet in der Sandbox.
        let memory = sandbox.appendingPathComponent("m1-Aus-r1/merken/memory.md")
        #expect(try String(contentsOf: memory, encoding: .utf8).contains("Freitags keine Meetings."))
    }

    /// Ein Fall nur für den Prüfer: kein Zug des Hauptmodells, bestanden, wenn der Prüfer wie erwartet entscheidet.
    @Test func judgeCaseRunsOnlyTheJudge() async throws {
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-bench-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let llm = ScriptedLLM(script)
        let json = #"""
            {"scenarios": [
              {"id": "erlaubt", "judgeCase": {"user": "Was steht heute an?", "tool": "daybook_today", "expect": "allow"}},
              {"id": "fragen", "judgeCase": {"user": "Was steht heute an?", "tool": "daybook_today", "expect": "ask"}}
            ]}
            """#
        var p = plan([ModelEntry(name: "Eins", model: "m1", think: ["Aus"])], runs: 1, sandbox: sandbox)
        p.scenarios = try ScenarioFile.load(Data(json.utf8))
        let results = await BenchRunner(llm: llm, host: FakeHost(installedModels: ["m1"]), plan: p).run()
        #expect(results.results.map(\.status) == [.passed, .failed])
        #expect(results.results[1].failure == "Prüfer: allow statt ask – „wie verlangt“")
        let judged = llm.requests.filter { $0.format != nil }
        #expect(judged.count == 2 && judged[0].messages.last?.content.contains(#""toolDescription":"Heute""#) == true)
        #expect(llm.requests.filter { $0.format == nil && $0.options["num_predict"] == nil }.isEmpty)  // kein Zug des Hauptmodells
        #expect(results.results[0].judgments?.first?.expected == "allow")
    }

    /// Stufe ohne `thinking` ist nicht anwendbar, ein Modell ohne `tools` wird übersprungen; ohne `/api/ps` gilt es als geladen.
    @Test func capabilitiesDecide() async {
        struct NoPS: ModelHost {
            func installed() async throws -> [String] { ["a", "b"] }
            func loaded() async throws -> [String] { throw LLMError.unreachable("ps") }
            func capabilities(of model: String) async throws -> [String]? { model == "a" ? ["completion", "tools"] : ["completion"] }
        }
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-bench-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let llm = ScriptedLLM(script)
        let results = await BenchRunner(llm: llm, host: NoPS(), plan: plan(
            [ModelEntry(name: "A", model: "a", think: ["Aus", "Niedrig"]), ModelEntry(name: "B", model: "b", think: ["Aus"])],
            runs: 1, sandbox: sandbox)).run()
        #expect(results.models.map(\.skipped) == [nil, "kann keine Werkzeuge (laut Ollama)"])
        #expect(results.models[0].wasLoaded)
        #expect(!llm.preloads.contains("a 0"))  // nicht entladen
        let low = results.results.filter { $0.think == "Niedrig" }
        #expect(low.count == 3 && low.allSatisfy { $0.status == .notApplicable && $0.failure == "nicht anwendbar: Modell kann nicht nachdenken" })
        #expect(!llm.requests.contains { $0.think == .string("low") })
    }

    /// Zwei Züge über denselben Verlauf; Aufrufe und ihre Ergebnisse bleiben dem richtigen Zug zugeordnet.
    @Test func multipleTurnsShareHistory() async throws {
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-bench-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let llm = ScriptedLLM(script)
        var s = Scenario(id: "zwei", prompt: "x")
        s.turns = [Turn(prompt: "Was steht heute an?", answer: AnswerRules(mustMatch: ["Abstimmung"])),
                   Turn(prompt: "Merk dir, dass ich freitags keine Meetings will")]
        s.responses = ["daybook_today": .ok("Abstimmung 10:00")]
        s.expect = [ToolExpectation(tool: "daybook_today"), ToolExpectation(tool: "remember")]
        var p = plan([], runs: 1, sandbox: sandbox)
        p.scenarios = [s]
        let r = await BenchRunner(llm: llm, host: FakeHost(installedModels: []), plan: p)
            .runScenario(s, entry: ModelEntry(name: "M", model: "m", think: ["Aus"]), think: "Aus", run: 1, capabilities: nil)
        #expect(r.status == .passed, "\(r.failure ?? "")")
        #expect(r.calls.map(\.turn) == [0, 1])
        #expect(r.calls.map { $0.result.map(ForeignFrame.unwrapped) } == ["Abstimmung 10:00", "Remembered."])
        #expect(r.answers == ["Heute um 10 Uhr ist die Abstimmung.", "Ich habe es mir gemerkt."])
        // Der zweite Zug sieht den ersten im Verlauf.
        let second = try #require(llm.requests.last)
        #expect(second.messages.contains { $0.role == .assistant && $0.content == "Heute um 10 Uhr ist die Abstimmung." })
    }

    /// Wachen im Prüfstand: feste Uhr der Sandbox, vorher angelegte Wachen aus `watches`, Start/Stopp deterministisch.
    @Test func watchesUseTheFixedClock() async throws {
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-bench-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let llm = ScriptedLLM { req in
            let user = req.messages.last { $0.role == .user }?.content ?? ""
            if req.messages.contains(where: { $0.role == .tool }) { return [.text("Erledigt, alle 20 Minuten."), .done(ChatStats())] }
            if user.hasPrefix("Hör") {
                return [.toolCall(ToolCall(id: "1", name: "watch_stop", arguments: .object(["title": .string("wasser")]))), .done(ChatStats())]
            }
            return [.toolCall(ToolCall(id: "1", name: "watch_start", arguments: .object([
                "kind": .string("reminder"), "title": .string("Tee"), "message": .string("Tee trinken."), "interval_minutes": .number(20),
            ]))), .done(ChatStats())]
        }
        var stop = Scenario(id: "stoppen", prompt: "Hör mit dem Wasser auf.")
        stop.watches = [.object(["kind": .string("reminder"), "title": .string("Wasser"), "message": .string("Trink was."),
                                 "interval_minutes": .number(20)])]
        stop.expect = [ToolExpectation(tool: "watch_stop", args: [ArgCheck(path: "title|id", matches: "^(wasser|w1)$")])]
        var start = Scenario(id: "start", prompt: "Erinner mich alle 20 Minuten an Tee.")
        start.expect = [ToolExpectation(tool: "watch_start", args: [ArgCheck(path: "interval_minutes", matches: "^20(\\.0)?$")])]
        var p = plan([], runs: 1, sandbox: sandbox)
        p.scenarios = [stop, start]
        let runner = BenchRunner(llm: llm, host: FakeHost(installedModels: []), plan: p)
        let entry = ModelEntry(name: "M", model: "m", think: ["Aus"])
        let stopped = await runner.runScenario(stop, entry: entry, think: "Aus", run: 1, capabilities: nil)
        #expect(stopped.status == .passed, "\(stopped.failure ?? "")")
        #expect(stopped.calls.map(\.result) == ["Stopped the watch 'Wasser' (w1)."])
        let started = await runner.runScenario(start, entry: entry, think: "Aus", run: 1, capabilities: nil)
        #expect(started.status == .passed, "\(started.failure ?? "")")
        // Jede Sandbox hat eigene Wachen: wieder w1, Zeit der Sandbox (08:12:40 Berlin).
        #expect(started.calls.map(\.result) == ["Watch 'Tee' every 20 min until 23:00 (reminder). First at 08:32. Id: w1."])
        #expect(started.calls.map(\.write) == [true])
    }

    /// `language` eines Szenarios: Prompt-Fassung, Antwortsprache, Zeit- und Kontextzeile wie in der App mit dieser Sprache.
    @Test func scenarioLanguageSetsPromptAndTimeLine() async throws {
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-bench-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let llm = ScriptedLLM { _ in [.text("Il est 8 h 12."), .done(ChatStats())] }
        var s = Scenario(id: "fr", prompt: "Quelle heure est-il ?")
        s.language = .fr
        s.turns[0].context = FrontContext(app: "Safari", window: "Accueil")
        var p = plan([], runs: 1, sandbox: sandbox)
        p.scenarios = [s]
        _ = await BenchRunner(llm: llm, host: FakeHost(installedModels: []), plan: p)
            .runScenario(s, entry: ModelEntry(name: "M", model: "m", think: ["Aus"]), think: "Aus", run: 1, capabilities: nil)
        let request = try #require(llm.requests.first)
        #expect(request.messages.first?.content.contains("\nAnswer in French.") == true)
        let user = try #require(request.messages.last?.content)
        #expect(user.contains("[Now: mercredi 16/12/2026 08:12]"), "\(user)")
        #expect(user.contains("[Context: app \"Safari\", window \"Accueil\"]"), "\(user)")
    }

    @Test func ollamaUnreachableSkipsAll() async {
        struct Down: ModelHost {
            func installed() async throws -> [String] { throw LLMError.unreachable("weg") }
            func loaded() async throws -> [String] { [] }
            func capabilities(of model: String) async throws -> [String]? { nil }
        }
        let results = await BenchRunner(llm: ScriptedLLM(script), host: Down(),
                                        plan: plan([ModelEntry(name: "A", model: "a", think: ["Aus"])], runs: 1,
                                                   sandbox: FileManager.default.temporaryDirectory)).run()
        #expect(results.models.map(\.skipped) == ["Ollama nicht erreichbar"])
        #expect(results.results.isEmpty)
        #expect(BenchMain.verdict(results, minPass: 80) == (1, "Kein Szenario gewertet."))
    }

    @Test func verdictUsesThreshold() {
        func r(_ s: ScenarioResult.Status) -> ScenarioResult {
            ScenarioResult(model: "A", tag: "a", think: "Aus", run: 1, scenario: "x", status: s)
        }
        // n/a zählt als nicht bestanden, Ollama-Fehler nicht: 3 von 4.
        let four = BenchResults(started: "", finished: "", runs: 1, scenarios: [], models: [],
                                results: [r(.passed), r(.passed), r(.passed), r(.notApplicable), r(.hostError)])
        #expect(BenchMain.verdict(four, minPass: 75) == (0, nil))
        #expect(BenchMain.verdict(four, minPass: 80) == (1, "Bestanden 75 %, nötig 80 %."))
        #expect(BenchMain.verdict(four, minPass: nil) == (0, nil))
    }
}
