import Foundation
import Testing
@testable import LotseBench

private func result(_ name: String, _ think: String, run: Int, _ scenario: String, _ status: ScenarioResult.Status,
                    ms: Int = 1000, grade: Grade? = nil, failure: String? = nil) -> ScenarioResult {
    var r = ScenarioResult(model: name, tag: name.lowercased(), think: think, run: run, scenario: scenario, status: status)
    guard status == .passed || status == .failed else { r.failure = failure; return r }
    r.totalMs = ms
    r.firstToolMs = ms / 2
    r.tokensPerSecond = 40
    r.steps = 2
    r.promptTokens = 3000
    r.cachedPromptTokens = 2500
    r.firstPromptTokens = 1000
    r.firstCachedPromptTokens = 900
    r.grade = grade
    r.failure = failure
    return r
}

private let partial = Grade(passed: false, tool: true, args: false, answer: true, forbidden: ["open"], wrong: ["a", "b"],
                            invented: ["angelegt"], reasons: ["x"])

private let fixed = BenchResults(
    started: "2026-12-16T10:00:00+01:00", finished: "", runs: 2, scenarios: ["heute", "ticket"],
    models: [
        ModelReport(name: "A", model: "a", think: ["Aus", "Niedrig"], loadMs: 4200, warmUpMs: ["Aus": 1500]),
        ModelReport(name: "B", model: "b", think: ["Aus"], wasLoaded: true),
        ModelReport(name: "C", model: "c", think: ["Aus"], skipped: "nicht installiert (ollama pull c)"),
    ],
    results: [
        result("A", "Aus", run: 1, "heute", .passed, ms: 3000),
        result("A", "Aus", run: 1, "ticket", .failed, ms: 5000, grade: partial, failure: "Antwort: leer"),
        result("A", "Aus", run: 2, "heute", .passed, ms: 3000), result("A", "Aus", run: 2, "ticket", .passed, ms: 5000),
        result("A", "Niedrig", run: 1, "heute", .passed, ms: 9000), result("A", "Niedrig", run: 1, "ticket", .passed, ms: 9000),
        result("A", "Niedrig", run: 2, "heute", .passed, ms: 9000), result("A", "Niedrig", run: 2, "ticket", .notApplicable),
        result("B", "Aus", run: 1, "heute", .failed, grade: partial, failure: "fehlt"),
        result("B", "Aus", run: 1, "ticket", .failed, failure: "kaputt"),
        result("B", "Aus", run: 2, "heute", .passed), result("B", "Aus", run: 2, "ticket", .hostError, failure: "Ollama: weg"),
    ])

struct SummaryTests {
    /// Nicht anwendbar zählt als nicht bestanden (sonst stünde ein Modell ohne Bildeingang besser da), Ollama-Fehler gar nicht.
    @Test func rankingCountsNotApplicableAsNotPassed() {
        let g = Summary.groups(fixed)
        #expect(g.map { "\($0.name) \($0.think)" } == ["A Aus", "A Niedrig", "B Aus"])
        #expect(g[1].passed == 3 && g[1].scored.count == 4 && g[1].notApplicable == 1)
        #expect(g[0].runRates.sorted() == [0.5, 1])
        #expect(g[0].medianTotalMs == 4000)
        #expect(g[2].scored.count == 3 && g[2].hostErrors == 1)
    }

    @Test func markdownHasRankingMatrixAndFailures() {
        let md = Summary.markdown(fixed)
        #expect(md.contains("Übersprungen: C (c): nicht installiert (ollama pull c)"))
        #expect(!md.contains("Fixture-Bündel"))  // ältere Ergebnisse ohne Angabe
        var mine = fixed
        mine.fixtures = "/tmp/bench"
        #expect(Summary.markdown(mine).contains("Fixture-Bündel: `/tmp/bench`"))
        #expect(md.contains("| 1 | A | Aus | 3/4 (75 %) | 50 %–100 % | 0 | 4,0 s | 2,0 s | 40,0 | 2,0 | 3000 | 2500 | 90 % | – | – | 2/1 | 1 | 0 | – | 4,2 s | 1,5 s |"))
        #expect(md.contains("| 2 | A | Niedrig | 3/4 (75 %) | 50 %–100 % | 1 | 9,0 s | 4,5 s |"))
        #expect(md.contains("| 3 | B | Aus | 1/3 (33 %), 1× gestört (Ollama/Anbieter) | 0 %–100 % | 0 |"))
        #expect(md.contains("| – | – |\n"))  // B: schon geladen, kein Aufwärmwert
        #expect(md.contains("| Szenario | A · Aus | A · Niedrig | B · Aus |"))
        #expect(md.contains("| heute | ✓ | ✓ | Teil 1/2 |"))
        #expect(md.contains("| ticket | Teil 1/2 | ✓ | ✗ |"))
        #expect(md.contains("- A · Aus · Lauf 1 · ticket: Antwort: leer"))
        #expect(md.contains("- B · Aus · Lauf 2 · ticket: Ollama: weg"))
    }

    /// Spalte „Prüfer“: Aufrufe, erlaubt/fragen, ohne Urteil, falsch gegen die Erwartung, Median der Dauer.
    @Test func judgeColumn() {
        var r = result("A", "Aus", run: 1, "heute", .passed)
        r.judgments = [JudgeRecord(tool: "t", decision: "allow", reason: "", ms: 400, expected: "allow", correct: true),
                       JudgeRecord(tool: "t", decision: "ask", reason: "", ms: 800, expected: "allow", correct: false),
                       JudgeRecord(tool: "u", decision: "ask", reason: "", ms: 10_000, failure: "timeout")]
        let g = Summary.Group(name: "A", tag: "a", think: "Aus", results: [r])
        #expect(g.judgeCell == "3× (1 erlaubt, 2 fragen), 1 ohne Urteil, 1 falsch, 0,8 s")
        #expect(Summary.Group(name: "A", tag: "a", think: "Aus", results: []).judgeCell == "–")
        var results = fixed
        results.results[0].judgments = r.judgments
        let md = Summary.markdown(results)
        #expect(md.contains("## Prüfer: falsch oder ohne Urteil"))
        #expect(md.contains(": t → ask (erwartet allow), 0,8 s") && md.contains(": u → ask, ohne Urteil: timeout, 10,0 s"))
    }

    @Test func cellShowsPartialPointsWhenNothingPassed() {
        #expect(Summary.cell([result("A", "Aus", run: 1, "x", .failed, grade: partial)]) == "Teil (W, T)")
        #expect(Summary.cell([result("A", "Aus", run: 1, "x", .notApplicable)]) == "–")
        #expect(Summary.cell([result("A", "Aus", run: 1, "x", .hostError)]) == "!")
        #expect(Summary.cell([]) == "–")
    }
}
