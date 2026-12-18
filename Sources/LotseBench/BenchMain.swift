import Foundation
import LotseCore

/// Modell-Prüfstand (Sprachassistent-Design, „Prüfen“): `make eval` und `make bench`. Läuft ohne Rechte, Bildschirm und
/// Eingaben; nur das Modell ist echt (Ollama, oder ein Cloud-Modell mit `<anbieter>/<id>` und API-Schlüssel).
///
///     LotseBench [--eval] [--models "a b"] [--think "Niedrig …"] [--runs N] [--scenarios "id …"] [--prompt en|de] [--min-pass 80]
///                [--dir Tests/Eval] [--fixtures <ordner>] [--out build/bench]
@main
enum BenchMain {
    struct Options: Equatable {
        var eval = false
        var models: [String] = []
        var runs = 1
        var scenarios: [String] = []
        /// Nur diese Stufen (sonst alle des Modells).
        var think: [String] = []
        var prompt: SystemPrompt.Variant?
        var minPass: Double?
        var dir = "Tests/Eval"
        /// Eigenes Fixture-Bündel statt der Daten in `dir` (`FixtureBundle`).
        var fixtures: String?
        var out = "build/bench"
    }

    static func parse(_ args: [String]) throws -> Options {
        var o = Options(), i = 0
        func value() throws -> String {
            i += 1
            guard i < args.count else { throw BenchError.invalid("\(args[i - 1]) braucht einen Wert") }
            return args[i]
        }
        func list(_ s: String) -> [String] { s.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init) }
        while i < args.count {
            switch args[i] {
            case "--eval": o.eval = true
            case "--models": o.models = list(try value())
            case "--runs":
                guard let n = Int(try value()), n >= 1 else { throw BenchError.invalid("--runs: ganze Zahl ab 1") }
                o.runs = n
            case "--scenarios": o.scenarios = list(try value())
            case "--think": o.think = list(try value())
            case "--prompt":
                let v = try value()
                guard let p = SystemPrompt.Variant(rawValue: v) else {
                    throw BenchError.invalid("--prompt: " + SystemPrompt.Variant.allCases.map(\.rawValue).joined(separator: "|"))
                }
                o.prompt = p
            case "--min-pass":
                guard let p = Double(try value()) else { throw BenchError.invalid("--min-pass: Prozent") }
                o.minPass = p
            case "--dir": o.dir = try value()
            case "--fixtures": o.fixtures = try value()
            case "--out": o.out = try value()
            default: throw BenchError.invalid("Unbekannte Option \(args[i])")
            }
            i += 1
        }
        return o
    }

    /// Modelle für diesen Lauf. `--eval`: das Standardmodell (Eintrag mit `default`, sonst der erste), nur die erste Stufe.
    /// Ohne `--models` alle Ollama-Modelle; Cloud-Modelle (`<anbieter>/<id>`, kosten Geld) nur, wenn sie in `--models` stehen.
    /// Ein Name in `--models`, den models.json nicht kennt, wird als Ollama-Tag mit Stufe Aus gemessen, mit Anbieter-Präfix
    /// als Cloud-Modell mit Stufe Niedrig.
    /// `--think`: nur diese Stufen je Modell (Modelle ohne eine davon fallen weg).
    static func select(_ all: [ModelEntry], _ o: Options) -> [ModelEntry] {
        if o.eval {
            guard var m = all.first(where: { $0.default == true }) ?? all.first else { return [] }
            m.think = [m.think.first ?? "Aus"]
            return [m]
        }
        let chosen = o.models.isEmpty ? all.filter { !ModelSelection.parse($0.model).provider.isCloud } : o.models.map { want in
            let model = cloudPrefixed(want)
            return all.first { $0.name == want || sameModel($0.model, want) || sameModel($0.model, model) }
                ?? ModelEntry(name: want, model: model, think: [ModelSelection.parse(model).provider.isCloud ? "Niedrig" : "Aus"])
        }
        guard !o.think.isEmpty else { return chosen }
        return chosen.compactMap { m in
            var m = m
            m.think = m.think.filter(o.think.contains)
            // Ausdrücklich genannt (MODELS): mit den verlangten Stufen statt still wegzufallen; eine Stufe, die ein
            // Ollama-Modell nicht kann, wird dann „nicht anwendbar“.
            if m.think.isEmpty, !o.models.isEmpty { m.think = o.think }
            return m.think.isEmpty ? nil : m
        }
    }

    /// Cloud-IDs ohne Präfix (`gpt-6-sol`, `claude-haiku-5-5`, `gemini-4-neon`) bekommen ihren Anbieter; alles andere bleibt.
    static func cloudPrefixed(_ name: String) -> String {
        guard !ModelSelection.parse(name).provider.isCloud else { return name }
        let prefixes: [(String, ModelProvider)] = [("claude-", .anthropic), ("gpt-", .openai), ("gemini-", .google)]
        guard let p = prefixes.first(where: { name.hasPrefix($0.0) })?.1, ModelSelection.isValidCloudID(name) else { return name }
        return ModelSelection(provider: p, id: name).qualified
    }

    static func main() async {
        do {
            exit(try await run(CommandLine.arguments.dropFirst().map { $0 }))
        } catch {
            err("LotseBench: \(error)")
            exit(2)
        }
    }

    static func run(_ args: [String]) async throws -> Int32 {
        let o = try parse(args)
        let bundle = try FixtureBundle(repo: URL(fileURLWithPath: o.dir, isDirectory: true),
                                       fixtures: o.fixtures.map { URL(fileURLWithPath: $0, isDirectory: true) })
        let models = select(try ModelEntry.load(Data(contentsOf: bundle.models)), o)
        var scenarios = try ScenarioFile.load(Data(contentsOf: bundle.scenarios))
        if !o.scenarios.isEmpty {
            if let unknown = o.scenarios.first(where: { id in !scenarios.contains { $0.id == id } }) {
                throw BenchError.invalid("Unbekanntes Szenario \(unknown)")
            }
            scenarios = scenarios.filter { o.scenarios.contains($0.id) }
        }
        let out = try outputDirectory(URL(fileURLWithPath: o.out, isDirectory: true))
        let sandbox = out.appendingPathComponent("sandbox", isDirectory: true)
        let approved = try BenchHome.prepare(from: bundle.root, sandbox: sandbox)
        let plan = BenchPlan(
            models: models, scenarios: scenarios, runs: o.eval ? 1 : o.runs,
            instructions: approved.instructions,
            servers: try MCPFixtureServer.load(Data(contentsOf: bundle.mcpTools)),
            promptVariant: o.prompt,
            screenshot: try Data(contentsOf: bundle.screenshot),
            images: ["desk": try Data(contentsOf: bundle.desk)],
            skills: SkillCatalog(root: approved.home.skillsDirectory),
            scriptTools: ToolCatalog(root: approved.home.toolsDirectory),
            sandbox: sandbox, approved: approved)
        if o.fixtures != nil { err("Fixture-Bündel: \(bundle.root.path)") }
        let invalid = plan.skills.scan().filter { !$0.isValid }
        if !invalid.isEmpty {
            throw BenchError.invalid("Ungültige Skills: " + invalid.map { "\($0.name) (\($0.problem ?? ""))" }.joined(separator: ", "))
        }
        let invalidTools = plan.scriptTools.scan().filter { !$0.isValid }
        if !invalidTools.isEmpty {
            throw BenchError.invalid("Ungültige Tools: " + invalidTools.map { "\($0.name) (\($0.problem ?? ""))" }.joined(separator: ", "))
        }
        let ollama = Settings().ollamaURL
        let keys = BenchKeys()
        let lookup: ModelRouter.KeyLookup = { keys.key($0) }
        // Rate-Limit und Überlastung: bis zu fünf Wiederholungen in einer Minute, bevor es als Störung zählt.
        let router = ModelRouter(ollama: OllamaClient(baseURL: ollama), key: lookup, make: ModelRouter.cloudClient(retry: .bench))
        let runner = BenchRunner(llm: router, host: OllamaHost(baseURL: ollama),
                                 plan: plan, progress: { err($0) }, keys: lookup)
        var results = await runner.run()
        results.fixtures = bundle.root.standardizedFileURL.path
        let summary = try write(results, to: out)
        FileHandle.standardOutput.write(Data(summary.utf8))
        err("Ergebnisse: \(out.path)")
        let (code, message) = verdict(results, minPass: o.minPass)
        if let message { err(message) }
        return code
    }

    /// Schreibt `results.json` und `summary.md`, gibt die Zusammenfassung zurück.
    static func write(_ results: BenchResults, to out: URL) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(results).write(to: out.appendingPathComponent("results.json"))
        let summary = Summary.markdown(results)
        try Data(summary.utf8).write(to: out.appendingPathComponent("summary.md"))
        return summary
    }

    /// 0, wenn die Schwelle erreicht ist (oder keine gilt); 1 darunter oder ohne gewertetes Ergebnis, mit Grund.
    /// Gezählt wie in der Rangliste: nicht anwendbar = nicht bestanden, Störungen von Ollama zählen nicht.
    static func verdict(_ results: BenchResults, minPass: Double?) -> (code: Int32, message: String?) {
        guard let minPass else { return (0, nil) }
        let scored = results.results.filter { $0.status != .hostError }
        guard !scored.isEmpty else { return (1, "Kein Szenario gewertet.") }
        let rate = Double(scored.filter { $0.status == .passed }.count) / Double(scored.count) * 100
        if rate < minPass { return (1, "Bestanden \(Int(rate.rounded())) %, nötig \(Int(minPass)) %.") }
        return (0, nil)
    }

    /// `<out>/<YYYY-MM-DD-HHMM>`, bei Kollision mit Zähler.
    static func outputDirectory(_ base: URL, now: Date = Date()) throws -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmm"
        let stamp = f.string(from: now)
        var dir = base.appendingPathComponent(stamp, isDirectory: true), n = 1
        while FileManager.default.fileExists(atPath: dir.path) {
            n += 1
            dir = base.appendingPathComponent("\(stamp)-\(n)", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func err(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
}

/// Woher ein Lauf seine Daten nimmt: aus `Tests/Eval` im Repo oder aus einem eigenen Bündel (`--fixtures`, `make bench
/// FIXTURES=…`), z. B. einem privaten mit den Exporten der eigenen MCP-Server. Ein Bündel hat denselben Aufbau wie
/// `Tests/Eval`: Pflicht sind `scenarios.json`, `fixtures/mcp-tools.json` und `instructions.md`; `skills/` und `tools/` sind
/// optional (fehlen sie, gibt es keine); `models.json`, `fixtures/bug.png` und `fixtures/desk.png` kommen aus dem Bündel, sonst aus dem Repo.
struct FixtureBundle: Equatable {
    /// Ordner mit Szenarien, Werkzeugen, Anweisungen, Skills und Tools (geht als Kopie in die Sandbox, `BenchHome`).
    var root: URL
    var scenarios: URL
    var mcpTools: URL
    var models: URL
    var screenshot: URL
    /// Bild eines Bildschirms ohne Fehler (Posteingang), für Szenarien mit mehreren Bildschirmen.
    var desk: URL

    init(repo: URL, fixtures: URL? = nil) throws {
        let fm = FileManager.default
        let root = fixtures ?? repo
        self.root = root
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
            throw BenchError.invalid("Fixture-Bündel fehlt: \(root.path)")
        }
        scenarios = root.appendingPathComponent("scenarios.json")
        mcpTools = root.appendingPathComponent("fixtures/mcp-tools.json")
        for required in [scenarios, mcpTools, root.appendingPathComponent("instructions.md")] where !fm.fileExists(atPath: required.path) {
            throw BenchError.invalid("Fixture-Bündel ohne \(required.path.dropFirst(root.path.count + 1)): \(root.path)")
        }
        func either(_ name: String) -> URL {
            let own = root.appendingPathComponent(name)
            return fm.fileExists(atPath: own.path) ? own : repo.appendingPathComponent(name)
        }
        models = either("models.json")
        screenshot = either("fixtures/bug.png")
        desk = either("fixtures/desk.png")
    }
}
