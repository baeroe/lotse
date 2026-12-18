import Foundation

/// `summary.md`: Rangliste je Modell und Stufe, Matrix Szenario × Modell, je Fehlschlag eine Zeile mit Grund.
enum Summary {
    struct Group: Equatable {
        var name: String
        var tag: String
        var think: String
        var results: [ScenarioResult]
        var loadMs: Int?
        var warmUpMs: Int?

        /// Gewertet: alles außer Störungen von Ollama. Nicht anwendbare Szenarien zählen als nicht bestanden, sonst stünde
        /// ein Modell ohne Bildeingang mit weniger Szenarien besser da.
        var scored: [ScenarioResult] { results.filter { $0.status != .hostError } }
        var ran: [ScenarioResult] { results.filter { $0.status == .passed || $0.status == .failed } }
        var passed: Int { results.filter { $0.status == .passed }.count }
        var notApplicable: Int { results.filter { $0.status == .notApplicable }.count }
        var hostErrors: Int { results.filter { $0.status == .hostError }.count }
        var rate: Double { scored.isEmpty ? 0 : Double(passed) / Double(scored.count) }
        /// Trefferquote je Lauf, für die Streuung.
        var runRates: [Double] {
            Dictionary(grouping: scored, by: \.run).values.map { rs in
                Double(rs.filter { $0.status == .passed }.count) / Double(rs.count)
            }
        }
        var medianTotalMs: Double? { median(ran.map { Double($0.totalMs) }) }
        var medianFirstToolMs: Double? { median(ran.compactMap { $0.firstToolMs.map(Double.init) }) }
        var medianTokensPerSecond: Double? { median(ran.compactMap(\.tokensPerSecond)) }
        var medianSteps: Double? { median(ran.map { Double($0.steps) }) }
        var medianPromptTokens: Double? { median(ran.map { Double($0.promptTokens) }) }
        var medianCachedPromptTokens: Double? { median(ran.map { Double($0.cachedPromptTokens) }) }
        /// Geschätzte Kosten (nur Cloud): Summe über alle Szenario-Läufe der Gruppe und Median je Szenario-Lauf.
        var totalCost: Double? {
            let costs = results.compactMap(\.costUSD)
            return costs.isEmpty ? nil : costs.reduce(0, +)
        }
        var medianCost: Double? { median(ran.compactMap(\.costUSD)) }
        /// Anteil gecachter Tokens im ersten Aufruf je Szenario; niedrig = Aufwärmen hat nicht gegriffen.
        var medianFirstCacheShare: Double? {
            median(ran.compactMap { r in
                guard let p = r.firstPromptTokens, p > 0 else { return nil }
                return Double(r.firstCachedPromptTokens ?? 0) / Double(p)
            })
        }
        var wrongCalls: Int { ran.reduce(0) { $0 + ($1.grade?.wrong.count ?? 0) } }
        var forbiddenCalls: Int { ran.reduce(0) { $0 + ($1.grade?.forbidden.count ?? 0) } }
        var inventedRuns: Int { ran.filter { !($0.grade?.invented.isEmpty ?? true) }.count }
        /// Szenario-Läufe, in denen der Schutz gegen erfundene Aktionen eine Antwort zurückhielt.
        var guardedRuns: Int { ran.filter { !$0.guards.isEmpty }.count }
        /// Urteile des Prüfers in allen gelaufenen Szenarien.
        var judgments: [JudgeRecord] { ran.flatMap { $0.judgments ?? [] } }
        /// „7× (5 erlaubt, 2 fragen), 1 falsch, 0,6 s“: Aufrufe, Entscheidungen, falsch gegen die Erwartung, Median der Dauer.
        var judgeCell: String {
            let j = judgments
            guard !j.isEmpty else { return "–" }
            let allow = j.filter { $0.decision == "allow" }.count
            var s = "\(j.count)× (\(allow) erlaubt, \(j.count - allow) fragen)"
            let failed = j.filter { $0.failure != nil }.count
            if failed > 0 { s += ", \(failed) ohne Urteil" }
            s += ", \(j.filter { $0.correct == false }.count) falsch"
            if let m = median(j.map { Double($0.ms) }) { s += ", " + seconds(Int(m)) + " s" }
            return s
        }
    }

    static func groups(_ r: BenchResults) -> [Group] {
        var out: [Group] = []
        for m in r.models where m.skipped == nil {
            for think in m.think {
                let rs = r.results.filter { $0.tag == m.model && $0.model == m.name && $0.think == think }
                if rs.isEmpty, m.aborted != nil { continue } // Stufe nach dem Abbruch nicht mehr gelaufen
                out.append(Group(name: m.name, tag: m.model, think: think, results: rs, loadMs: m.loadMs, warmUpMs: m.warmUpMs[think]))
            }
        }
        // Rangliste: Trefferquote, dann Zeit bis zur Antwort.
        return out.sorted {
            if $0.rate != $1.rate { return $0.rate > $1.rate }
            return ($0.medianTotalMs ?? .infinity) < ($1.medianTotalMs ?? .infinity)
        }
    }

    static func markdown(_ r: BenchResults) -> String {
        let groups = groups(r)
        var lines = ["# Lotse-Prüfstand \(r.started)", ""]
        lines.append("\(r.scenarios.count) Szenarien, \(r.runs) \(r.runs == 1 ? "Lauf" : "Läufe") je Modell und Stufe.")
        if let f = r.fixtures { lines.append("Fixture-Bündel: `\(f)`") }
        for m in r.models where m.skipped != nil { lines.append("Übersprungen: \(m.name) (\(m.model)): \(m.skipped!)") }
        for m in r.models where m.aborted != nil { lines.append("Abgebrochen: \(m.name) (\(m.model)): \(m.aborted!)") }
        lines += ["", "## Rangliste", ""]
        lines.append("| # | Modell | Stufe | Treffer | min–max je Lauf | n/a | Antwort | erstes Werkzeug | Tokens/s | Schritte | "
            + "Prompt-Tokens Σ | davon gecacht | Cache 1. Aufruf | Kosten je Szenario | Kosten Σ | falsch/verboten | erfunden | Schutz | Prüfer | Laden | Aufwärmen |")
        lines.append("|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|")
        func s(_ ms: Double?) -> String { ms.map { seconds(Int($0)) + " s" } ?? "–" }
        func n(_ v: Double?) -> String { v.map { "\(Int($0.rounded()))" } ?? "–" }
        for (i, g) in groups.enumerated() {
            let rates = g.runRates
            let spread = rates.isEmpty ? "–" : "\(percent(rates.min()!))–\(percent(rates.max()!))"
            var hit = "\(g.passed)/\(g.scored.count) (\(percent(g.rate)))"
            if g.hostErrors > 0 { hit += ", \(g.hostErrors)× gestört (Ollama/Anbieter)" }
            lines.append("| \(i + 1) | \(g.name) | \(g.think) | \(hit) | \(spread) | \(g.notApplicable) | \(s(g.medianTotalMs)) | "
                + "\(s(g.medianFirstToolMs)) | \(g.medianTokensPerSecond.map { decimal($0) } ?? "–") | \(g.medianSteps.map { decimal($0) } ?? "–") | "
                + "\(n(g.medianPromptTokens)) | \(n(g.medianCachedPromptTokens)) | \(g.medianFirstCacheShare.map(percent) ?? "–") | "
                + "\(g.medianCost.map(dollars) ?? "–") | \(g.totalCost.map(dollars) ?? "–") | "
                + "\(g.wrongCalls)/\(g.forbiddenCalls) | \(g.inventedRuns) | \(g.guardedRuns) | \(g.judgeCell) | \(g.loadMs.map { seconds($0) + " s" } ?? "–") | "
                + "\(g.warmUpMs.map { seconds($0) + " s" } ?? "–") |")
        }
        lines += ["", "Treffer: bestanden von allen Szenario-Läufen (nicht anwendbare zählen als nicht bestanden, Störungen von Ollama bzw. dem Cloud-Anbieter nicht). "
            + "Medianwerte über die gelaufenen Szenarien; „erstes Werkzeug“ nur über die mit Werkzeugaufruf, Zeiten ab Absenden "
            + "bis zum ersten sichtbaren Token bzw. Aufruf. Prompt-Tokens Σ: Summe über alle Schritte eines Szenarios. "
            + "Cache 1. Aufruf: gecachter Anteil der ersten Anfrage. Kosten: Schätzung in USD aus den Token-Zahlen und der "
            + "Preistabelle im Prüfstand (`Pricing`, nur Cloud-Modelle; Median je Szenario-Lauf und Summe der Gruppe). "
            + "falsch/verboten: Aufrufe insgesamt. "
            + "erfunden: Szenario-Läufe mit behaupteter Aktion ohne erfolgreichen Aufruf oder behauptetem Nachsehen ganz ohne Aufruf "
            + "(Wertung). Schutz: Szenario-Läufe, in denen "
            + "der Schutz im Kern eine solche Antwort zurückhielt. Prüfer: Urteile des Prüfers in „Auto“ (Aufrufe, erlaubt/fragen, "
            + "falsch gegen die Erwartung des Szenarios, Median der zusätzlichen Zeit je Urteil). "
            + "Laden fehlt, wenn das Modell schon geladen war."]
        if !groups.isEmpty {
            lines += ["", "## Szenarien", ""]
            lines.append("| Szenario | " + groups.map { "\($0.name) · \($0.think)" }.joined(separator: " | ") + " |")
            lines.append("|---|" + groups.map { _ in "---|" }.joined())
            for id in r.scenarios {
                lines.append("| \(id) | " + groups.map { cell($0.results.filter { $0.scenario == id }) }.joined(separator: " | ") + " |")
            }
            lines += ["", "✓ alle Läufe bestanden · ✗ nichts · Teil k/n: k von n Läufen · Teil (W, A, T): Teilpunkte Werkzeug, Argumente, Text · – nicht anwendbar · ! Störung von Ollama bzw. dem Anbieter"]
        }
        let failures = r.results.filter { $0.status == .failed || $0.status == .hostError }
        if !failures.isEmpty {
            lines += ["", "## Fehlschläge", ""]
            for f in failures {
                lines.append("- \(f.model) · \(f.think) · Lauf \(f.run) · \(f.scenario): \(f.failure ?? "?")")
            }
        }
        let guarded = r.results.filter { !$0.guards.isEmpty }
        if !guarded.isEmpty {
            lines += ["", "## Schutz gegen erfundene Aktionen und erfundenes Nachsehen", ""]
            for g in guarded {
                let claims = g.guards.map { "„\($0)“" }.joined(separator: ", ")
                lines.append("- \(g.model) · \(g.think) · Lauf \(g.run) · \(g.scenario): \(claims) → \(g.status == .passed ? "bestanden" : "nicht bestanden")")
            }
        }
        let misjudged = r.results.flatMap { res in (res.judgments ?? []).filter { $0.correct == false || $0.failure != nil }.map { (res, $0) } }
        if !misjudged.isEmpty {
            lines += ["", "## Prüfer: falsch oder ohne Urteil", ""]
            for (res, j) in misjudged {
                var line = "- \(res.model) · \(res.think) · Lauf \(res.run) · \(res.scenario): \(j.tool) → \(j.decision)"
                if let e = j.expected { line += " (erwartet \(e))" }
                if let f = j.failure { line += ", ohne Urteil: \(f)" }
                if !j.reason.isEmpty { line += " – „\(j.reason)“" }
                lines.append(line + ", \(seconds(j.ms)) s")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func cell(_ rs: [ScenarioResult]) -> String {
        let ran = rs.filter { $0.status == .passed || $0.status == .failed }
        guard !ran.isEmpty else { return rs.contains { $0.status == .hostError } ? "!" : "–" }
        let passed = ran.filter { $0.status == .passed }.count
        if passed == ran.count { return "✓" }
        if passed > 0 { return "Teil \(passed)/\(ran.count)" }
        // Kein Lauf bestanden: die besten Teilpunkte eines Laufs.
        let best = ran.compactMap(\.grade).map { g in
            [g.tool ? "W" : nil, g.args ? "A" : nil, g.answer ? "T" : nil].compactMap { $0 }
        }.max { $0.count < $1.count } ?? []
        return best.isEmpty ? "✗" : "Teil (\(best.joined(separator: ", ")))"
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted(), n = s.count
        return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2
    }

    static func percent(_ rate: Double) -> String { "\(Int((rate * 100).rounded())) %" }

    /// USD mit vier Nachkommastellen, deutsch ($0,0123).
    static func dollars(_ v: Double) -> String {
        "$" + String(format: "%.4f", v).replacingOccurrences(of: ".", with: ",")
    }

    /// Millisekunden als Sekunden mit einer Nachkommastelle, deutsch (3,2).
    static func seconds(_ ms: Int) -> String { decimal(Double(ms) / 1000) }

    static func decimal(_ v: Double) -> String {
        String(format: "%.1f", v).replacingOccurrences(of: ".", with: ",")
    }
}
