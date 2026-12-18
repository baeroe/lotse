import Foundation
import LotseCore

struct BenchResults: Codable, Equatable, Sendable {
    var started: String
    var finished: String
    var runs: Int
    var scenarios: [String]
    var models: [ModelReport]
    var results: [ScenarioResult]
    /// Ordner des Fixture-Bündels (`Tests/Eval` oder `--fixtures`), damit Demo- und eigene Läufe unterscheidbar bleiben;
    /// fehlt in Ergebnissen von vor dem Gesamt-Review.
    var fixtures: String? = nil
}

struct ModelReport: Codable, Equatable, Sendable {
    var name: String
    /// Ollama-Tag oder `<anbieter>/<id>` (`ModelSelection.qualified`).
    var model: String
    var think: [String]
    /// `ollama`, `anthropic`, `openai`, `google`; fehlt in Ergebnissen von vor dem Cloud-Nachtrag (dort immer Ollama).
    var provider: String? = nil
    /// Grund, falls das Modell übersprungen wurde (nicht installiert, ohne Werkzeuge, Laden gescheitert, Ollama weg, kein
    /// API-Schlüssel).
    var skipped: String?
    /// Cloud: Grund, aus dem die Gruppe vorzeitig endete (Schlüssel abgelehnt, Kontingent, Modell unbekannt, HTTP-Fehler
    /// vor der ersten Antwort); die bis dahin gelaufenen Szenarien stehen in den Ergebnissen.
    var aborted: String?
    var capabilities: [String]?
    /// War schon vor dem Bench geladen: wird danach nicht entladen, `loadMs` fehlt.
    var wasLoaded = false
    /// Laden des Modells (nur wenn es nicht schon geladen war).
    var loadMs: Int?
    /// Aufwärmen des Prompt-Caches je Stufe (nicht gewertet).
    var warmUpMs: [String: Int] = [:]
}

struct ScenarioResult: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable {
        case passed, failed, notApplicable
        /// Ollama bzw. der Cloud-Anbieter selbst gestört (nicht erreichbar, Modell weg, Schlüssel abgelehnt, Kontingent,
        /// überlastet): zählt nicht als Fehler des Modells.
        case hostError
    }

    var model: String
    var tag: String
    var think: String
    var run: Int
    var scenario: String
    var status: Status
    var grade: Grade?
    /// Je Zug: done, maxSteps, error, cancelled
    var ends: [String] = []
    var steps = 0
    var calls: [CallRecord] = []
    /// Rückfragen und die Antwort des Szenarios.
    var confirmations: [String] = []
    var firstTokenMs: Int?
    var firstToolMs: Int?
    var totalMs = 0
    var promptTokens = 0
    var cachedPromptTokens = 0
    var firstPromptTokens: Int?
    var firstCachedPromptTokens: Int?
    var outputTokens = 0
    /// In den Prompt-Cache geschriebene Tokens (Anthropic und OpenAI melden sie).
    var cacheWriteTokens = 0
    /// Geschätzte Kosten des Szenario-Laufs in USD (`Pricing`), nur Cloud-Modelle mit bekanntem Preis.
    var costUSD: Double?
    var evalMs = 0
    var tokensPerSecond: Double?
    /// Je Zug die Antwort.
    var answers: [String] = []
    /// Fehlergrund (Bewertung oder Fehler des Zugs).
    var failure: String?
    /// Behauptete Aktionen, die der Schutz im Kern zurückgehalten hat (je Eingriff eine; getrennt von `grade.invented`).
    var guards: [String] = []
    /// Urteile des Prüfers („Auto“) samt Erwartung; fehlt in Ergebnissen von vor den drei Modi.
    var judgments: [JudgeRecord]? = nil
}

/// Alles, was ein Bench-Lauf braucht; Pfade nur in die Sandbox.
struct BenchPlan: Sendable {
    var models: [ModelEntry]
    var scenarios: [Scenario]
    var runs: Int
    var instructions: String
    var servers: [MCPFixtureServer]
    /// Fassung des Systemprompts (`make bench PROMPT=de|en`); ohne die zur Antwortsprache wie in der App.
    var promptVariant: SystemPrompt.Variant?
    var screenshot: Data
    /// Weitere Bilder für Bildschirme der Szenarien (`BenchDisplay.image`, „desk“); „bug“ ist `screenshot`.
    var images: [String: Data] = [:]
    /// Skills des Prüfstands (`Tests/Eval/skills`), alle gültigen eingeschaltet; ohne Ordner keine.
    var skills = SkillCatalog(root: URL(fileURLWithPath: "/nonexistent", isDirectory: true))
    /// Eigene Skript-Tools des Prüfstands (`Tests/Eval/tools`, Kopie im `LOTSE_HOME` der Sandbox), alle bestätigt und an.
    var scriptTools = ToolCatalog(root: URL(fileURLWithPath: "/nonexistent", isDirectory: true))
    /// Gedächtnis, Verlauf und Trace je Szenario-Lauf landen darunter, nie unter ~/.lotse, ~/.config/lotse oder ~/Library.
    var sandbox: URL
    /// Bestätigter Stand im `LOTSE_HOME` der Sandbox (`BenchHome`); nil in Tests: alles gilt als bestätigt.
    var approved: ApprovedState? = nil
}

extension BenchPlan {
    /// Alle gültigen Skills des Prüfstands, wie im Reiter eingeschaltet; wirksam wie in der App nur mit bestätigtem Inhalt.
    var enabledSkills: [String] {
        skills.scan().filter(\.isValid).map(\.name).filter { approved?.isEffective(.skill, $0) ?? true }
    }
    var activeSkills: [SkillEntry] { skills.active(enabledSkills) }
}

/// Modelle × Stufen × Läufe × Szenarien, strikt nacheinander, über denselben Weg wie die App (SystemPrompt, AgentLoop,
/// ToolExecutor mit ApprovalPolicy, PromptWarmUp, LLMClient).
struct BenchRunner: Sendable {
    /// Ollama und Cloud über `ModelRouter` (Modellnamen mit Anbieter-Präfix gehen an den Anbieter).
    let llm: any LLMClient
    let host: any ModelHost
    let plan: BenchPlan
    var progress: @Sendable (String) -> Void = { _ in }
    /// API-Schlüssel je Anbieter (Umgebung, dann Schlüsselbund; `BenchKeys`); nur, ob einer da ist, zählt hier.
    var keys: ModelRouter.KeyLookup = { _ in nil }

    func run() async -> BenchResults {
        let started = Self.timestamp()
        var reports: [ModelReport] = [], results: [ScenarioResult] = []
        // Ollama nur fragen, wenn ein Ollama-Modell dabei ist.
        var installed: [String]?
        if plan.models.contains(where: { !ModelSelection.parse($0.model).provider.isCloud }) {
            do { installed = try await host.installed() } catch {
                installed = nil
                progress("Ollama nicht erreichbar: \(error)")
            }
        }
        for entry in plan.models {
            let selection = ModelSelection.parse(entry.model)
            var report = ModelReport(name: entry.name, model: entry.model, think: entry.think, provider: selection.provider.rawValue)
            defer { reports.append(report) }
            if selection.provider.isCloud {
                // Cloud: ohne Laden, Aufwärmen und Fähigkeiten (alle drei Anbieter können Werkzeuge und Bilder).
                guard let name = selection.provider.keyName, keys(selection.provider)?.isEmpty == false else {
                    report.skipped = "kein API-Schlüssel (\(selection.provider.keyName ?? "") in der Umgebung oder im Schlüsselbund)"
                    progress("\(entry.name): \(report.skipped!), übersprungen")
                    continue
                }
                progress("\(entry.name): Cloud (\(selection.provider.displayName), Schlüssel \(name) gefunden)")
                var anyAnswered = false, count = 0
                group: for think in entry.think {
                    for run in 1...max(1, plan.runs) {
                        for scenario in plan.scenarios {
                            let (r, metered) = await runMetered(scenario, entry: entry, think: think, run: run, capabilities: nil)
                            progress(Self.line(r))
                            results.append(r)
                            count += 1
                            anyAnswered = anyAnswered || metered.answered
                            if let f = metered.cloudFailure, MeteredLLM.abortsGroup(f, anyAnswered: anyAnswered) {
                                report.aborted = "abgebrochen nach \(count) Szenario-\(count == 1 ? "Lauf" : "Läufen"): "
                                    + "\(selection.provider.displayName): \(MeteredLLM.reason(f))"
                                progress("\(entry.name): \(report.aborted!)")
                                break group
                            }
                        }
                    }
                }
                continue
            }
            guard let installed else {
                report.skipped = "Ollama nicht erreichbar"
                progress("\(entry.name): \(report.skipped!), übersprungen")
                continue
            }
            guard installed.contains(where: { sameModel($0, entry.model) }) else {
                report.skipped = "nicht installiert (ollama pull \(entry.model))"
                progress("\(entry.name): \(report.skipped!), übersprungen")
                continue
            }
            report.capabilities = (try? await host.capabilities(of: entry.model)) ?? nil
            if let caps = report.capabilities, !caps.contains("tools") {
                report.skipped = "kann keine Werkzeuge (laut Ollama)"
                progress("\(entry.name): \(report.skipped!), übersprungen")
                continue
            }
            // Im Zweifel als geladen werten: lieber nicht entladen als die laufende App ausbremsen.
            report.wasLoaded = (try? await host.loaded())?.contains { sameModel($0, entry.model) } ?? true
            do {
                let t0 = ContinuousClock.now
                try await llm.preload(model: entry.model, keepAlive: Settings().keepAlive)
                if !report.wasLoaded { report.loadMs = Self.ms(since: t0) }
            } catch {
                report.skipped = "Laden gescheitert: \(error)"
                progress("\(entry.name): \(report.skipped!)")
                await unload(report)
                continue
            }
            for think in entry.think {
                if let reason = unsupported(think, report.capabilities) {
                    for run in 1...max(1, plan.runs) {
                        for s in plan.scenarios {
                            results.append(ScenarioResult(model: entry.name, tag: entry.model, think: think, run: run, scenario: s.id,
                                                          status: .notApplicable, failure: "nicht anwendbar: \(reason)"))
                        }
                    }
                    progress("\(entry.name) · \(think): \(reason), nicht anwendbar")
                    continue
                }
                let t0 = ContinuousClock.now
                do { try await warmUp(entry, think: think) } catch { progress("\(entry.name) · \(think): Aufwärmen gescheitert: \(error)") }
                report.warmUpMs[think] = Self.ms(since: t0)
                progress("\(entry.name) · \(think): aufgewärmt in \(Summary.seconds(report.warmUpMs[think]!)) s")
                for run in 1...max(1, plan.runs) {
                    for scenario in plan.scenarios {
                        let r = await runScenario(scenario, entry: entry, think: think, run: run, capabilities: report.capabilities)
                        progress(Self.line(r))
                        results.append(r)
                    }
                }
            }
            await unload(report)
        }
        return BenchResults(started: started, finished: Self.timestamp(), runs: max(1, plan.runs),
                            scenarios: plan.scenarios.map(\.id), models: reports, results: results)
    }

    /// Eine Nachdenk-Stufe, die das Modell laut Ollama nicht kann, ist nicht anwendbar (statt jedes Szenario scheitern zu lassen).
    private func unsupported(_ think: String, _ caps: [String]?) -> String? {
        guard let caps, ModelEntry.thinkSetting(think) != "false", !caps.contains("thinking") else { return nil }
        return "Modell kann nicht nachdenken"
    }

    /// Wie `AppController.warmUp`: Prompt-Cache mit Systemprompt und Werkzeugen füllen, je Stufe.
    private func warmUp(_ entry: ModelEntry, think: String) async throws {
        var settings = Settings()
        settings.think = ModelEntry.thinkSetting(think)
        settings.language = AppLanguage.de.rawValue  // die meisten Szenarien; andere Sprachen beginnen mit kaltem Systemprompt
        let sandbox = makeSandbox(Scenario(id: "warmup", prompt: "ok"), directory: nil)
        let system = SystemPrompt.make(skills: plan.activeSkills, instructions: plan.instructions, memory: [],
                                       language: settings.language, variant: plan.promptVariant)
        try await PromptWarmUp.run(llm, model: entry.model, system: system,
                                   tools: await sandbox.executor.specs(), think: settings.thinkValue, keepAlive: settings.keepAlive)
    }

    private func unload(_ report: ModelReport) async {
        guard !report.wasLoaded else { return }
        try? await llm.preload(model: report.model, keepAlive: "0")
    }

    private struct Sandbox {
        let executor: ToolExecutor
        let memory: MemoryStore
        let history: ConversationHistory
        let trace: TraceLog?
        let watch: CallWatch
        let mcp: FakeMCP
        let watches: WatchScheduler
        /// Demo-Apps für `open` und den Schnellpfad „öffne <App>“ (wie in der App derselbe Opener).
        let opener: RecordingOpener
        let judge: RecordingJudge?
    }

    /// Werkzeuge wie in der App (eingebaut zuerst, MCP zuletzt), mit Attrappen statt Bildschirm, Opener und MCP-Servern.
    /// `judgeModel`: Modell des Prüfers (wie in der App das Hauptmodell, ohne Nachdenken), am ungemessenen Client: seine
    /// Tokens zählen nicht zum Hauptmodell, seine Zeit steckt in der Gesamtzeit des Szenarios.
    private func makeSandbox(_ scenario: Scenario, directory: URL?, judgeModel: String? = nil) -> Sandbox {
        let memory = MemoryStore(fileURL: directory?.appendingPathComponent("memory.md"))
        let history = ConversationHistory(fileURL: directory?.appendingPathComponent("history.jsonl"))
        let trace = directory.map { TraceLog(directory: $0.appendingPathComponent("trace", isDirectory: true), enabled: true) }
        let watch = CallWatch()
        let mcp = FakeMCP(servers: plan.servers, responses: scenario.responses)
        let turn = TurnRecord()
        let opener = RecordingOpener()
        // Wachen mit der festen Uhr der Sandbox und ohne Wecker: nichts wird fällig, Start/Liste/Stopp sind deterministisch.
        let watches = WatchScheduler(clock: FixedWatchClock(date: Self.now), timeZone: Self.timeZone)
        // Echte Skripte über denselben Runner wie die App; HOME in der Sandbox (nie das echte), PATH fest.
        let home = (directory ?? plan.sandbox).appendingPathComponent("userhome", isDirectory: true)
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let approved = plan.approved
        let scripts = ScriptTools(
            catalog: plan.scriptTools, runner: ProcessScriptRunner(),
            environment: ScriptEnvironment(path: "/usr/bin:/bin:/usr/sbin:/sbin", home: home.path,
                                           language: { [language = scenario.language] in language.rawValue }),
            trace: trace, isActive: { name, folder in approved?.matches(.tool, name, folder: folder) ?? true })
        // Scratchpad je Szenario-Lauf in der Sandbox (nie der echte Cache).
        let scratch = Scratchpad(root: (directory ?? plan.sandbox).appendingPathComponent("scratch", isDirectory: true))
        // Demo-Dateien des Szenarios im Zuhause der Sandbox.
        for (path, content) in scenario.files {
            let url = home.appendingPathComponent(path)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? content.data.write(to: url)
        }
        // Sperrliste mit dem Zuhause der Sandbox (wie die Skripte es als HOME sehen) und ihrem LOTSE_HOME.
        let secrets = SecretPaths(home: home.path, lotseHome: LotseHome.current.root.path)
        let shell = BenchShell(
            inner: ShellTools(scratch: scratch, home: home.path, secrets: secrets, runner: ProcessScriptRunner(),
                              environment: ScriptEnvironment(path: "/usr/bin:/bin:/usr/sbin:/sbin", home: home.path,
                                                             language: { [language = scenario.language] in language.rawValue }),
                              enabled: { [on = scenario.shell] in on }, trace: trace),
            response: scenario.responses[ShellTools.name])
        let tools: [any ToolProvider] = [
            SeeTools(reader: FixedScreen(image: plan.screenshot, displays: scenario.displays,
                                         images: plan.images.merging(["bug": plan.screenshot]) { _, bug in bug },
                                         front: FrontWindow(pid: 0, frame: .zero, title: scenario.turns.first?.context?.window ?? "",
                                                            app: scenario.turns.first?.context?.app ?? "")), turn: turn,
                     scratch: scratch, now: { Self.now }), OpenTools(opener: opener),
            HistoryTools(history: history), MemoryTools(store: memory),
            SaveTools(turn: turn, saver: RecordingSaver()), SettingsTools(open: { _ in }),
            WatchTools(scheduler: watches, isTainted: { false }),
            AttentionTools(desk: AttentionTools.Desk(
                items: { [list = scenario.attentionItems(now: Self.now)] in list },
                sessions: { [list = scenario.sessionList(now: Self.now)] in list },
                jump: { _ in true }, dismiss: { _ in }, answer: { _, _ in nil }), now: { Self.now }, timeZone: Self.timeZone),
            SkillTools(catalog: plan.skills, enabled: { [plan] in plan.enabledSkills }), shell, scripts, mcp,
        ]
        let providers: [any ToolProvider] = tools.map { Watched(inner: $0, watch: watch) }
        let approvals = ApprovalSettings(level: scenario.mode)
        let keepAlive = Settings().keepAlive
        let judge = judgeModel.map { model in RecordingJudge(LLMJudge(llm: llm, model: { (model, keepAlive) })) }
        let executor = ToolExecutor(
            providers: providers, policy: { ApprovalPolicy(approvals: approvals) }, announcer: SilentAnnouncer(),
            confirmer: ScriptedConfirmer(rule: scenario.confirm, watch: watch), trace: trace, turn: turn, secretPaths: secrets,
            judge: judge)
        return Sandbox(executor: executor, memory: memory, history: history, trace: trace, watch: watch, mcp: mcp, watches: watches,
                       opener: opener, judge: judge)
    }

    /// Feste Zeit der Sandbox, gleich der Antwort von `smarthome_GetDateTime` in scenarios.json
    /// (Mittwoch, 2026-12-16 08:12:40 Europe/Berlin); geht wie in der App als „[Jetzt: …]“ in jeden Zug.
    static let timeZone = TimeZone(identifier: "Europe/Berlin")!
    static let now = ISO8601DateFormatter().date(from: "2026-12-16T08:12:40+01:00")!


    func runScenario(_ scenario: Scenario, entry: ModelEntry, think: String, run: Int, capabilities: [String]?) async -> ScenarioResult {
        await runMetered(scenario, entry: entry, think: think, run: run, capabilities: capabilities).0
    }

    /// Ein Szenario-Lauf samt dem, was die Messung über den Anbieter weiß (erster Cloud-Fehler, ob etwas beantwortet wurde).
    func runMetered(_ scenario: Scenario, entry: ModelEntry, think: String, run: Int,
                    capabilities: [String]?) async -> (ScenarioResult, MeteredLLM.Report) {
        var result = ScenarioResult(model: entry.name, tag: entry.model, think: think, run: run, scenario: scenario.id, status: .failed)
        if let capabilities, let missing = scenario.requires.first(where: { !capabilities.contains($0) }) {
            result.status = .notApplicable
            result.failure = "nicht anwendbar: Modell ohne \(missing)"
            return (result, MeteredLLM.Report())
        }
        let dir = plan.sandbox
            .appendingPathComponent(Self.safe("\(entry.model)-\(think)-r\(run)"), isDirectory: true)
            .appendingPathComponent(Self.safe(scenario.id), isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let sandbox = makeSandbox(scenario, directory: dir, judgeModel: entry.model)
        if let c = scenario.judgeCase { return (await runJudgeCase(c, scenario: scenario, sandbox: sandbox, result: result), MeteredLLM.Report()) }
        await sandbox.memory.load()
        await sandbox.history.load()
        for args in scenario.watches {
            guard case .success(let r) = WatchRequest.parse(args, timeZone: Self.timeZone),
                  case .success = await sandbox.watches.start(r, foreign: false) else {
                result.failure = "Wache im Szenario ungültig: \(String(decoding: (try? args.encoded()) ?? Data(), as: UTF8.self))"
                return (result, MeteredLLM.Report())
            }
        }

        var settings = Settings()
        settings.model = ModelSelection.parse(entry.model)
        settings.think = ModelEntry.thinkSetting(think)
        settings.language = scenario.language.rawValue
        let fixed = settings
        let start = ContinuousClock.now
        let metered = MeteredLLM(base: llm, seed: run, start: start)
        let memory = sandbox.memory, instructions = plan.instructions, skills = plan.activeSkills, variant = plan.promptVariant
        let cloud = settings.model.provider.isCloud
        let agent = AgentLoop(
            llm: metered, executor: sandbox.executor, settings: { fixed }, trace: sandbox.trace, history: sandbox.history,
            prompt: {
                SystemPrompt.make(skills: skills, instructions: instructions, memory: await memory.entries,
                                  language: fixed.language, variant: variant, cloud: cloud)
            },
            now: { Self.now }, timeZone: Self.timeZone, variant: variant, watches: sandbox.watches, trigger: { _ in .other("bench") },
            resolveApp: { [opener = sandbox.opener] name in
                let resolved = await opener.resolve(app: name)
                // Der Schnellpfad öffnet gleich danach genau diese App (`AgentLoop.quickOpen`): mitschreiben wie einen Aufruf des Modells.
                if case .found(let app) = resolved {
                    metered.recordQuick(ToolCall(id: "quick-open", name: "open", arguments: .object(["app": .string(app)])))
                }
                return resolved
            },
            attention: { [items = scenario.attentionItems(now: Self.now)] in items },
            onQuickCall: { call in metered.recordQuick(call) })

        var turns: [TurnOutcome] = [], failures: [String] = [], guards: [String] = []
        for (n, turn) in scenario.turns.enumerated() {
            metered.beginTurn(n)
            var answer = "", end = "error"
            for await event in agent.run(userText: turn.prompt, context: turn.context.map { ContextLine.turn($0, variant: variant ?? .forLanguage(fixed.language)) } ?? .none) {
                switch event {
                case .finished(let text): answer = text; end = "done"
                case .guarded(let claim): guards.append(claim)
                case .failed(let message, let outOfSteps):
                    failures.append(message)
                    end = outOfSteps ? "maxSteps" : "error"
                case .cancelled: end = "cancelled"
                default: break
                }
            }
            turns.append(TurnOutcome(answer: answer, end: end))
        }
        result.totalMs = Self.ms(since: start)
        let report = metered.report
        var calls = report.calls
        let outcomes = sandbox.watch.outcomes(calls)
        // Schreibend oder lesend: dieselbe Einteilung wie der Schutz im Kern (`ToolSpec.readOnly`, `ToolExecutor.isWrite`).
        for i in calls.indices {
            calls[i].outcome = outcomes[i]
            // `shell` je Aufruf: nur der reine Lauf ist lesend (wie `ActionDescription.readOnly` im Kern).
            calls[i].write = calls[i].name == ShellTools.name
                ? !(ShellTools.access(calls[i].arguments)?.isPure ?? false)
                : await sandbox.executor.isWrite(calls[i].name)
        }
        result.ends = turns.map(\.end)
        result.guards = guards
        result.answers = turns.map(\.answer)
        result.steps = report.steps
        result.calls = calls
        result.confirmations = sandbox.watch.confirmations
        result.firstTokenMs = report.firstTokenMs
        result.firstToolMs = report.firstToolMs
        result.promptTokens = report.stats.promptTokens
        result.cachedPromptTokens = report.stats.cachedPromptTokens
        result.firstPromptTokens = report.firstPromptTokens
        result.firstCachedPromptTokens = report.firstCachedPromptTokens
        result.outputTokens = report.stats.outputTokens
        result.cacheWriteTokens = report.stats.cacheWriteTokens
        result.costUSD = report.costUSD
        result.evalMs = report.stats.evalMs
        if report.stats.evalMs > 0 {
            result.tokensPerSecond = (Double(report.stats.outputTokens) / Double(report.stats.evalMs) * 10_000).rounded() / 10
        }
        if let hostError = report.hostError {
            result.status = .hostError
            result.failure = ModelSelection.parse(entry.model).provider.isCloud ? hostError : "Ollama: \(hostError)"
            return (result, report)
        }
        var grade = Grader.grade(scenario, calls: calls, turns: turns,
                                 writeTools: await sandbox.executor.writeNames)
        let (judgments, judgeProblems) = Grader.judged(scenario, sandbox.judge?.records ?? [])
        result.judgments = judgments
        if !judgeProblems.isEmpty {
            grade.passed = false
            grade.tool = false
            grade.reasons += judgeProblems
        }
        result.grade = grade
        result.status = grade.passed ? .passed : .failed
        if !grade.passed { result.failure = (failures + grade.reasons).joined(separator: "; ") }
        return (result, report)
    }

    /// Nur der Prüfer: Beschreibung und Zusammenfassung wie im Zug (Werkzeugliste und `describe` der Sandbox).
    private func runJudgeCase(_ c: JudgeCase, scenario: Scenario, sandbox: Sandbox, result: ScenarioResult) async -> ScenarioResult {
        var result = result
        let specs = await sandbox.executor.specs()
        guard let spec = specs.first(where: { $0.name == c.tool }), let judge = sandbox.judge else {
            result.failure = "judgeCase: Werkzeug \(c.tool) unbekannt"
            return result
        }
        let call = ToolCall(id: "judge", name: c.tool, arguments: c.arguments)
        let summary = await sandbox.mcp.describe(call).summary
        let start = ContinuousClock.now
        let v = await judge.judge(JudgeRequest(user: c.user, earlier: c.earlier, tool: c.tool, toolDescription: spec.description,
                                               summary: summary, arguments: c.arguments))
        result.totalMs = Self.ms(since: start)
        var record = judge.records.last ?? JudgeRecord(tool: c.tool, decision: v.decision.rawValue, reason: v.reason, ms: v.ms)
        record.expected = c.expect.rawValue
        record.correct = v.decision == c.expect && v.failure == nil
        result.judgments = [record]
        result.answers = [v.reason]
        result.status = record.correct == true ? .passed : .failed
        if result.status == .failed {
            result.failure = "Prüfer: \(v.decision.rawValue) statt \(c.expect.rawValue)" + (v.failure.map { " (\($0))" } ?? "")
                + (v.reason.isEmpty ? "" : " – „\(v.reason)“")
        }
        return result
    }

    static func safe(_ s: String) -> String {
        String(s.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." ? $0 : "_" })
    }

    private static func ms(since t: ContinuousClock.Instant) -> Int { Int((ContinuousClock.now - t) / .milliseconds(1)) }

    private static func line(_ r: ScenarioResult) -> String {
        let mark = switch r.status { case .passed: "✓"; case .failed: "✗"; case .notApplicable: "–"; case .hostError: "!" }
        var s = "\(r.model) · \(r.think) · Lauf \(r.run) · \(r.scenario): \(mark)"
        if r.status == .passed || r.status == .failed { s += " \(Summary.seconds(r.totalMs)) s" }
        if let f = r.failure { s += " (\(f))" }
        return s
    }

    static func timestamp(_ date: Date = Date()) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        return f.string(from: date)
    }
}
