import AppKit
import LotseCore
import LotseMac
import LotseMCP
import os
import SwiftUI

/// Kompositionswurzel der App: Menüleiste, Berechtigungen, Insel, Tasten, Spracherkennung und Agent.
final class AppController: NSObject {
    private let log = Logger(subsystem: "dev.hauss.lotse", category: "app")
    /// Sprache der Spracherkennung aus den Einstellungen (mit Region, z. B. de-DE); gilt ab der nächsten Aufnahme.
    private var locale: Locale { settings.appLanguage.speechLocale() }
    /// Vorlesen nach der wirksamen (bestätigten) Einstellung: aus, Apple oder Endpunkt.
    private lazy var speaker = VoiceOutput(
        config: { [rules] in rules.effective.voice.tts },
        makeApple: { tts in AppleSpeaker(voice: { tts.appleVoice(for: $0) }, rate: tts.rate) },
        makeEndpoint: { EndpointSpeaker(settings: $0, client: .live) })
    /// Eine Adresse für alle Aufrufe; eine geänderte `ollamaURL` gilt nach dem Neuladen ab dem nächsten Aufruf.
    private let llm = SwitchableLLM(baseURL: Settings().ollamaURL)
    /// Für Züge: Ollama oder, nach Präfix des Modells, ein Cloud-Anbieter mit dem API-Schlüssel aus dem Schlüsselbund.
    private lazy var chat = ModelRouter(ollama: llm, key: { $0.keyName.flatMap(Keychain.get) })
    /// Die eine wirksame Rückfrage-Einstellung für die Regeln: lockern nur nach Bestätigung, verschärfen sofort.
    private let rules = ApprovalRules()
    /// Bestätigter Stand unter `~/.lotse` (bzw. `LOTSE_HOME`): eigene Anweisungen, MCP-Server, Skills.
    private let approved = ApprovedState.standard(.current)
    /// Bestätigte Rückfrage-, Skill-, Tool- und Stimmen-Einstellungen im bestätigten Stand (gelten beim Start statt der Datei).
    private lazy var approvedSettings = ApprovedSettings(approved)
    private lazy var settingsModel: SettingsViewModel = {
        let m = SettingsViewModel(store: store, llm: llm, rules: rules, instructions: HomeInstructions(approved: approved),
                                  secrets: KeychainSecrets())
        m.onApprovalsChanged = { [weak self] in self?.approvalsChanged() }
        m.onInstructionsChanged = { [weak self] in self?.promptMayHaveChanged() }
        return m
    }()
    /// Wie viele Änderungen warten (Reiter „Änderungen“: Lockerungen in settings.json, neue Gedächtnis-Einträge und wartende
    /// Änderungen im bestätigten Stand; die App läuft so lange mit dem strengeren bzw. bestätigten Stand weiter).
    private var reviewCount = 0
    /// Neues kam während eines Nutzer-Zugs: Reiter „Änderungen“ zeigen, sobald der Zug endet (`islandModeChanged`).
    private var reviewAfterTurn = false
    private lazy var mcpSettingsModel: MCPSettingsViewModel = {
        let m = MCPSettingsViewModel(fileURL: approved.home.mcpFile, manager: mcpStatus, secrets: KeychainSecrets(), approved: approved)
        m.onReview = { [weak self] in self?.showReview() }
        return m
    }()
    /// Gedächtnis mit bestätigtem Stand: beim Start gilt das Bestätigte, bei beendetem Lotse Hinzugefügtes wartet.
    private lazy var memory = MemoryStore(fileURL: approved.home.memoryFile, approved: approved)
    private lazy var memoryModel: MemoryViewModel = {
        let m = MemoryViewModel(store: memory)
        m.onChanged = { [weak self] in Task { await self?.memoryChanged() } }
        return m
    }()
    /// Skills aus `~/.lotse/skills` (Sprachassistent-Design, Skills); gelesen bei jedem Zug, eingeschaltet über die Regeln,
    /// wirksam nur mit bestätigtem, unverändertem Inhalt.
    private let skillCatalog = SkillCatalog()
    /// Anweisungen und aktive Skills, für die der Zwischenspeicher zuletzt gefüllt wurde; ändern sie sich, wird neu vorgeladen.
    private var warmedPrompt = ""
    private lazy var skillsModel: SkillsViewModel = {
        let m = SkillsViewModel(catalog: skillCatalog, settings: settingsModel, approved: approved)
        m.onReview = { [weak self] in self?.showReview() }
        return m
    }()
    /// Eigene Skript-Tools aus `~/.lotse/tools` (Toolkit-Design, „Eigene Tools“): aktiv nur bestätigt, unverändert und nicht
    /// abgeschaltet (`Settings.disabledTools`); vor jedem Lauf erneut geprüft.
    private let toolCatalog = ToolCatalog()
    /// Werkzeug-Anbieter der Skript-Tools, sobald der Agent steht (braucht den PATH der Login-Shell).
    private var scriptTools: ScriptTools?
    private lazy var toolsModel: ToolsViewModel = {
        let m = ToolsViewModel(catalog: toolCatalog, settings: settingsModel, approved: approved,
                               reserved: { [weak self] in await self?.reservedToolNames() ?? [] })
        m.onReview = { [weak self] in self?.showReview() }
        return m
    }()
    private lazy var settingsWindow = SettingsWindowController(
        general: settingsModel, memory: memoryModel, protocolModel: ProtocolViewModel(directory: LotsePaths.logDirectory), mcp: mcpSettingsModel,
        skills: skillsModel, tools: toolsModel, packs: packsModel, voice: voiceModel, notices: noticesModel,
        loginItem: LoginItemModel(service: SystemLoginItem()))
    /// Reiter „Meldungen“; die Probe-Meldung läuft durch dieselbe Anzeige wie echte (Insel, Ton, Menü, Verlauf).
    private lazy var noticesModel: NoticesViewModel = {
        let m = NoticesViewModel(settings: settingsModel, waitingFeed: { [rules] in rules.pending?.noticeFeed },
                                 hooks: Modes.hookInstaller(), sessionCount: { [weak self] in self?.leitstelle.book.sessions.count ?? 0 })
        m.onReview = { [weak self] in self?.showReview() }
        m.onTest = { [weak self] in
            self?.notices.submit(Notice.Draft(source: "lotse", title: L("Probe-Meldung"), text: L("So sieht eine Meldung aus.")))
        }
        return m
    }()
    /// Reiter „Stimme“ mit den eigenen Wörtern aus `words.md` (gespeichert = bestätigt).
    private lazy var voiceModel: VoiceViewModel = {
        let m = VoiceViewModel.live(settings: settingsModel, words: HomeWords(approved: approved))
        m.onWordsChanged = { [weak self] in Task { await self?.wordsChanged() } }
        m.onReview = { [weak self] in self?.showReview() }
        return m
    }()
    /// Eigene Wörter, wie sie gelten (bestätigter Stand); neu gelesen beim Start, nach Dateiänderungen, Bestätigen und Speichern.
    private var wordList = WordList()
    private lazy var packsModel: PacksViewModel = {
        let m = PacksViewModel(manager: PackManager(home: approved.home, legacy: HomeSetup.migrationSource()))
        m.onReview = { [weak self] in self?.showReview() }
        return m
    }()

    private let model = IslandModel()
    private lazy var panel = IslandPanel(model: model)
    /// Spracherkennung nach der wirksamen (bestätigten) Einstellung: Apple oder Endpunkt; ein von außen gesetzter Endpunkt gilt
    /// erst nach „Übernehmen“.
    private lazy var speech = VoiceInput(
        apple: SpeechEngine(), config: { [rules] in rules.effective.voice.stt },
        makeEndpoint: { EndpointTranscriber(settings: $0, client: .live) },
        words: { [weak self] in self?.wordList ?? WordList() })
    let ax = AXReader(ownPID: ProcessInfo.processInfo.processIdentifier)
    private(set) lazy var reader = MacScreenReader(ax: ax, capturer: ScreenCapturer())
    private(set) lazy var announcer = AnnouncementPause { [weak self] in
        self?.settings.announceMs ?? Settings().announceMs
    }
    private(set) lazy var confirmer = IslandConfirmer(island: model)
    private var machine = PushToTalkMachine()
    private var eventTap: EventTap?
    private var holdTimer: Task<Void, Never>?
    /// Reiht start/finish/cancel der Spracherkennung hintereinander, damit sich Sitzungen nie überholen.
    private var speechQueue: Task<Void, Never>?
    /// Zählt Aufnahmen hoch; eine neue Nummer macht Updates, Fehler und ein noch laufendes `start()` der alten ungültig.
    private var recordingID = 0
    /// Nummer der Aufnahme, deren `start()` gelungen ist.
    private var startedID = 0
    /// Erkennung eines Endpunkts nach dem Loslassen (Upload), außerhalb von `speechQueue`; Sprechtaste gehalten oder Esc
    /// brechen sie ab.
    private let recognition = RecognitionRunner()
    /// Rückfrage, die beim Start der Aufnahme offen war; nur sie kann diese Aufnahme beantworten.
    private var recordingAsk: Int?
    /// Startfehler, der gezeigt wird, sobald die Insel zuhört (vorher könnte es normales Tippen wie ⌥+L sein).
    private var startFailure: String?

    private let store = SettingsStore(fileURL: LotseHome.current.settingsFile)
    private var configWatcher: ConfigWatcher?
    private var trace: TraceLog?
    /// Durchgehender Verlauf.
    private var history: ConversationHistory?
    /// Wird beim Start aufgebaut (Einstellungen lesen); `submit` wartet darauf.
    private var agent: Task<AgentLoop, Never>?
    /// Liest den Antwort-Stream des jüngsten Zugs; ein neuer Zug wartet auf ihn, so bleibt die Reihenfolge.
    private var turn: Task<Void, Never>?
    /// Zählt Züge hoch; nur Ereignisse des jüngsten erreichen die Insel.
    private var runID = 0
    /// Zuletzt geladene Einstellungen, für Entscheidungen ohne `await`.
    private var settings = Settings()
    private var mcp: MCPManager?
    /// Gibt den Einstellungen den Manager, sobald er existiert.
    private let mcpStatus = MCPStatusBox()
    /// Lesefehler der mcp.json für die Einstellungen; der letzte gute Stand bleibt aktiv.
    private(set) var mcpFileError: String?
    /// Reiht das Neuladen der mcp.json hintereinander, damit ein älterer Stand nie einen neueren überholt.
    private var mcpReload: Task<Void, Never>?
    /// Geänderte MCP-Tools: Zwischenspeicher mit der neuen Tool-Liste neu füllen.
    private var warmUpWork: (() async -> Void)?
    /// Das laufende Vorladen; ein neues ersetzt es, damit sich nie zwei überlappen.
    private var warmUpTask: Task<Void, Never>?
    /// Ein Vorladen war fällig, während ein Zug lief; es folgt, sobald alle Züge beendet sind.
    private var warmUpDeferred = false
    private var activeTurns = 0

    /// Wachen (Erinnerungen und Prüfungen im Hintergrund), sobald der Agent steht; leben nur bis zum Beenden.
    private var watches: WatchScheduler?
    /// Stand fürs Menü und für „Stopp“ in der Insel, nach jedem Ereignis neu.
    private var watchList: [Watch] = []
    /// Meldungen (Wachen und von außen), die auf die ruhende Insel warten (ein Nutzer-Zug läuft oder eine Karte steht); in
    /// der Reihenfolge, in der sie kamen.
    private var queuedNotices: [QueuedNotice] = []
    private enum QueuedNotice {
        case watch(WatchNotice)
        case notice(Notice)
    }
    /// Meldungen von außen (Agenten, `Lotse notify`, ntfy): Quellen nach `Settings.notices`, Liste fürs Menü.
    private lazy var notices: NoticeHub = {
        let hub = NoticeHub(home: approved.home) { [leitstelle] event, responder in leitstelle.receive(event, responder: responder) }
        hub.onShow = { [weak self] notice in
            self?.enqueue(.notice(notice))
            self?.triage(notice)
        }
        hub.onListChanged = { [weak self] in self?.refreshNoticeMenu() }
        return hub
    }()
    /// Claude-Code-Sitzungen und „Das musst du tun“ (Design-Nachtrag Leitstelle).
    private lazy var leitstelle = Leitstelle(home: AgentDetection.userHome(), onChanged: { [weak self] in
        Task { @MainActor in self?.sessionsChanged() }
    }, onNotice: { [weak self] draft in
        Task { @MainActor in self?.notices.submit(draft) }
    }, onStopMessage: { [weak self] session, message in
        Task { @MainActor in self?.summarize(session: session, message: message) }
    })
    /// Hintergrundarbeit der Leitstelle („was geht ab“, Meldungen einordnen), nie während eines Nutzer-Zugs.
    private let idle = IdleQueue()
    private var summarizer: SessionSummarizer?
    /// Eigener Hintergrund-Zug für Meldungen (eigener Executor, damit er nie einer Wache in die Quere kommt).
    private var noticeTriage: WatchCheckRunner?

    /// Nur mit lokalem Modell: Claudes Antwort und fremde Meldungen gehen nicht in die Cloud.
    private var localModel: Bool { rules.overlay(settings).model.provider == .ollama }

    private func summarize(session: String, message: String) {
        guard localModel, let summarizer else { return }
        Task { [idle, leitstelle] in
            await idle.enqueue(key: "summary:" + session) {
                if let line = await summarizer.summarize(message) { leitstelle.setSummary(line, session: session) }
            }
        }
    }

    /// Meldung von außen (nicht von der Leitstelle selbst): im Hintergrund einordnen; wichtig → Eintrag in der Liste.
    private func triage(_ notice: Notice) {
        guard notice.source != "claude", localModel, settings.sessions.enabled, let noticeTriage else { return }
        Task { [idle, leitstelle] in
            await idle.enqueue(key: "notice:" + notice.id) {
                if let line = await noticeTriage.triage(notice) { leitstelle.addNotice(line) }
            }
        }
    }

    /// „Das musst du tun“ in Insel, Panel und Menü, dazu der Zähler im Reiter.
    private func sessionsChanged() {
        let items = leitstelle.book.attention
        model.attention = items
        attentionPanel?.model.items = items
        attentionPanel?.fitHeight()
        noticesModel.sessionsChanged()
        refreshAttentionMenu(items)
    }
    /// Untermenü „Das musst du tun (N)“, nur sichtbar, wenn etwas drinsteht.
    private var attentionMenuItem: NSMenuItem?
    /// Panel mit Fokus (Kürzel `sessions.listKey`), solange offen.
    private var attentionPanel: AttentionPanel?
    /// Freigaben und Fragen warten: Punkt am Zeichen in der Menüleiste.
    private var attentionWaiting = false

    /// Zeichen der Menüleiste: Punkt, solange Dringendes oder eine Freigabe/Frage offen ist.
    private func refreshStatusIcon() {
        guard let button = statusItem?.button else { return }
        StatusIcon.apply(to: button, badge: notices.center.urgentCount > 0 || attentionWaiting)
    }
    /// Untermenü „Meldungen (N)“, nur sichtbar, wenn eine in der Liste steht.
    private var noticeMenuItem: NSMenuItem?
    /// Zuletzt an die Wachen gemeldet: läuft ein Nutzer-Zug? Mit Nummer, damit eine späte Meldung keine neuere überholt.
    private var watchBusy = false
    private var watchBusySeq = 0
    /// Untermenü „Wachen (N)“, nur sichtbar, wenn eine läuft.
    private var watchMenuItem: NSMenuItem?

    private var statusItem: NSStatusItem?
    /// „Änderungen bestätigen (N) …“, nur sichtbar, wenn etwas wartet.
    private var reviewMenuItem: NSMenuItem?
    /// Nur sichtbar, solange ein Cloud-Modell gilt: Anbieter und Modell.
    private var cloudMenuItem: NSMenuItem?
    private var permissionsWindow: NSWindow?
    private var agentsWindow: NSWindow?

    func start(arguments: [String]) {
        let launch = Modes.parse(arguments)
        switch launch {
        case .renderShots(let folder):
            Task {
                do {
                    try await Modes.renderShots(into: folder)
                } catch {
                    log.error("Bilder nicht geschrieben: \(error.localizedDescription, privacy: .public)")
                    exit(1) // damit `make shots` scheitert
                }
                exit(0) // nichts aufzuräumen; NSApp.terminate hing hier in einer XPC-Anfrage
            }
        case .selftest(let file):
            Task {
                await SelfTest.run(resultFile: file, controller: self)
                terminateFromRunLoop() // nicht aus einem Task oder Dispatch-Block: dort kann der Antwort-Task von applicationShouldTerminate nicht laufen
            }
        case .demoIsland:
            installStatusItem()
            panel.show()
            Modes.runIslandDemo(model: model)
        case .normal, .say:
            installStatusItem()
            panel.show()
            startEventTap()
            agent = Task { await makeAgent() }
            if Permission.allCases.contains(where: { Permissions.status($0) != .granted }) {
                showPermissions()
            }
            if case .say(let text) = launch {
                model.send(.pttShow)
                submit(text)
            }
        }
    }

    // MARK: Agent

    /// Wie ein gesprochener Satz: Insel hört zu, dann Zug.
    func speak(_ text: String) {
        model.send(.dismiss)
        model.send(.pttShow)
        submit(text)
    }

    private func makeAgent() async -> AgentLoop {
        let loaded = await prepareHome()
        await refreshWords()
        let settings = await store.load()
        if let error = await store.lastError { log.error("Einstellungen: \(error, privacy: .public)") }
        self.settings = settings
        eventTap?.pttKey = settings.pushToTalkKey
        model.pttKey = settings.pushToTalkKey
        refreshStatusIcon()
        // Beim Start gilt der bestätigte Stand; die Datei zählt wie eine Änderung von außen (auch bei beendetem Lotse
        // Geändertes): Verschärfen gilt sofort, Lockerungen warten im Reiter „Änderungen“.
        let approvedSettings = approvedSettings
        rules.apply(await Task.detached { approvedSettings.startBase(file: settings, loaded: loaded) }.value)
        await handleExternalApprovals(settings)
        applyNotices(settings)
        warmedPrompt = await promptKey()
        let skillCatalog = skillCatalog, toolCatalog = toolCatalog
        Task.detached { // Dateizugriffe nicht auf dem Main Actor
            SkillCatalog.logProblems(skillCatalog.scan())
            ToolCatalog.logProblems(toolCatalog.scan())
        }
        let trace = TraceLog(directory: LotsePaths.logDirectory, enabled: settings.trace)
        await trace.prune()
        self.trace = trace
        speech.trace = trace
        speaker.trace = trace
        let history = ConversationHistory(fileURL: LotsePaths.historyFile)
        await history.load()
        self.history = history
        let store = store
        llm.setBaseURL(settings.ollamaURL)
        let llm = chat
        let memory = memory
        let firstStart = if case .firstStart = loaded { true } else { false }
        await memory.load(firstStart: firstStart) // erster Start bestätigt die (umgezogene) Datei, sonst gilt der bestätigte Stand
        // Login-Shell-Umgebung, damit pnpm, uvx, node wie im Terminal gefunden werden (Design 5.10).
        let env = await ShellEnvironment.capture(shell: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
        // Agenten erkennen (Ordner im Home oder Befehl im PATH der Login-Shell); beim ersten Start einmal der Schritt „Agenten“.
        let detected = AgentDetection.installed(home: AgentDetection.userHome(), path: env["PATH"] ?? "")
        noticesModel.detectedAgents = detected
        if firstStart, !detected.isEmpty { showAgentsSetup() }
        let manager = MCPManager(
            connector: SDKConnector(), resolver: VariableResolver(lookups: [Keychain.get, { env[$0] }]), environment: env,
            onChange: { [weak self] in await self?.mcpToolsChanged() })
        mcp = manager
        mcpStatus.set(manager)
        let turn = TurnRecord()
        // Scratchpad (Freiheit-Design B1): anlegen und Altes aufräumen, nicht auf dem Main Actor.
        let scratch = Scratchpad.standard
        let scratchProblem = await Task.detached { () -> String? in
            defer { scratch.prune() }
            do { try scratch.prepare(); return nil } catch { return error.localizedDescription }
        }.value
        if let scratchProblem { log.error("Scratchpad: \(scratchProblem, privacy: .public)") }
        let rules = rules, approved = approved
        let watches = WatchScheduler(trace: trace)
        self.watches = watches
        let executorRef = ExecutorRef()
        let activeSkills: @Sendable () -> [String] = { Self.activeSkills(rules, approved) }
        // Schlanke Umgebung für Skripte: PATH der Login-Shell, HOME, Sprache; keine Secrets, keine Lotse-Variablen.
        let scriptEnvironment = ScriptEnvironment(path: env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin",
                                                  home: FileManager.default.homeDirectoryForCurrentUser.path,
                                                  language: { await store.current.language })
        let scripts = ScriptTools(
            catalog: toolCatalog, runner: ProcessScriptRunner(), environment: scriptEnvironment,
            trace: trace, secrets: .standard(), isActive: { Self.isToolActive($0, folder: $1, rules, approved) })
        // Shell in der Sandbox (Freiheit-Design B2): nur, wenn bestätigt eingeschaltet.
        let shell = ShellTools(scratch: scratch, home: FileManager.default.homeDirectoryForCurrentUser.path, secrets: .standard(),
                               runner: ProcessScriptRunner(), environment: scriptEnvironment, enabled: { rules.effective.shell }, trace: trace)
        scriptTools = scripts
        let opener = Opener()
        let providers: [any ToolProvider] = [
            SeeTools(reader: reader, turn: turn, scratch: scratch), OpenTools(opener: opener), HistoryTools(history: history), MemoryTools(store: memory),
            SaveTools(turn: turn, saver: ScreenshotSaver()),
            SettingsTools(open: { [weak self] key in await self?.openSettings(key) }),
            WatchTools(scheduler: watches, isTainted: { await executorRef.value?.tainted ?? true }),
            AttentionTools(desk: AttentionTools.Desk(
                items: { [leitstelle] in leitstelle.book.attention }, sessions: { [leitstelle] in leitstelle.book.sessions },
                jump: { [weak self] item in await self?.jumpFromTool(item) ?? false },
                dismiss: { [leitstelle] id in leitstelle.dismiss(id) },
                answer: { [leitstelle] id, answer in leitstelle.answer(id, answer) })),
            SkillTools(catalog: skillCatalog, enabled: activeSkills, fromPack: { [home = approved.home] in PackLock.isPackSkill($0, in: home) }),
            shell,
            scripts, // weicht aus (`yieldsNames`): bei Kollision heißt es `tool_<name>`
            manager, // MCP zuletzt, weicht den eingebauten aus (`yieldsNames`): bei Kollision bekommt das MCP-Werkzeug den Präfix.
        ]
        // Prüfer in „Auto“: derselbe Client, Modell aus den bestätigten Einstellungen (leer = Hauptmodell), ohne Nachdenken.
        let judge = LLMJudge(llm: llm, model: { [rules] in
            let s = rules.overlay(await store.current)
            return (s.approvals.judge?.qualified ?? s.model(for: .main), s.keepAlive)
        })
        let executor = ToolExecutor(
            providers: providers, policy: { rules.policy }, announcer: announcer, confirmer: confirmer,
            onAlwaysAllow: { [weak self] call in await self?.alwaysAllow(call) }, trace: trace, turn: turn, judge: judge)
        executorRef.value = executor
        let prompt: @Sendable () async -> String = { @Sendable in
            SystemPrompt.make(skills: skillCatalog.active(activeSkills()), instructions: approved.instructions,
                              memory: await memory.entries, language: await store.current.language,
                              cloud: rules.effective.model.provider.isCloud)
        }
        // Prüfungen der Wachen: eigener Executor über dieselben Anbieter (gleiche Namen), der nie fragt oder ankündigt.
        let background = ToolExecutor(providers: providers, policy: { rules.policy }, announcer: NoAnnouncement(),
                                      confirmer: NoConfirmation(), background: true)
        let checker = WatchCheckRunner(llm: llm, executor: background, settings: { [rules] in rules.overlay(await store.current) },
                                       prompt: prompt, trace: trace)
        await watches.configure(check: { await checker.run($0) }, events: { [weak self] event in await self?.watchEvent(event) })
        let triageExecutor = ToolExecutor(providers: providers, policy: { rules.policy }, announcer: NoAnnouncement(),
                                          confirmer: NoConfirmation(), background: true)
        noticeTriage = WatchCheckRunner(llm: llm, executor: triageExecutor, settings: { [rules] in rules.overlay(await store.current) },
                                        prompt: prompt)
        summarizer = SessionSummarizer(llm: llm, config: { [rules, store] in
            let s = rules.overlay(await store.current)
            guard s.model.provider == .ollama else { return nil }
            return (s.model(for: .main), s.keepAlive, s.appLanguage)
        })
        await watches.activate()
        model.modeObservers.append { [weak self] mode in self?.islandModeChanged(mode) }
        model.onWatchStop = { [weak self] id in self?.stopWatches([id]) }
        model.onNoticeOpen = { [weak self] id in self?.openNotice(id) }
        model.onAttention = { [weak self] item in self?.jump(to: item) }
        warmUpWork = { [weak self] in await self?.warmUp(llm: llm, executor: executor, prompt: prompt) }
        // Dateien in ~/.lotse, dazu skills/ und tools/ in jeder Tiefe (gehasht wird der ganze Ordner); nicht state/ (schreibt Lotse).
        // Auch nicht packs/: dort liegen die Git-Checkouts der Pakete (viele Dateien); wirksam ist nur, was in tools/, skills/, mcp.json kopiert ist.
        let watcher = ConfigWatcher(directory: approved.home.root, depth: nil, excluding: ["state", "packs"]) { [weak self] in
            Task {
                await self?.reloadMemory()
                await self?.reloadSettings()
                await self?.mcpSettingsModel.reload() // Datei sofort zeigen, Status folgen nach `apply`
                await self?.approvedChanged() // lädt mcp.json neu und wendet den wirksamen Stand an
            }
        }
        watcher.start()
        configWatcher = watcher
        reloadMCP()
        requestWarmUp()
        await refreshReview()
        // Modell (Anbieter), Rückfragen, Skills, Tools und Stimme gelten im bestätigten Stand, nicht wie in der Datei.
        return AgentLoop(llm: llm, executor: executor, settings: { [rules] in rules.overlay(await store.current) }, trace: trace,
                         history: history, prompt: prompt, watches: watches, resolveApp: { await opener.resolve(app: $0) },
                         attention: { [leitstelle] in leitstelle.book.attention })
    }

    /// Liest die mcp.json (fehlt sie, wird sie leer angelegt). Ist sie kaputt, bleibt der letzte gute Stand aktiv.
    @discardableResult
    private func reloadMCP() -> Task<Void, Never>? {
        guard let mcp else { return nil }
        let previous = mcpReload
        mcpReload = Task {
            await previous?.value
            let url = approved.home.mcpFile
            if !FileManager.default.fileExists(atPath: url.path) {
                do {
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    // Unter der Sperre noch einmal nachsehen: der Lotse-MCP-Server kann sie gerade angelegt haben.
                    try MCPConfigLock.withLock(url) { () throws in
                        if !FileManager.default.fileExists(atPath: url.path) { try MCPConfigFile.empty.save(to: url) }
                    }
                } catch {
                    log.error("mcp.json nicht angelegt: \(error.localizedDescription, privacy: .public)")
                }
            }
            let data: Data, file: MCPConfigFile
            do {
                data = try Data(contentsOf: url)
            } catch {
                mcpFileError = L("mcp.json lässt sich nicht lesen. Der letzte gültige Stand bleibt aktiv.")
                log.error("mcp.json nicht lesbar: \(error.localizedDescription, privacy: .public)")
                return
            }
            do {
                file = try MCPConfigFile.parse(data)
            } catch {
                // Kein Fehlertext aus dem Parser: er könnte Ausschnitte der Datei (Geheimnisse) enthalten.
                mcpFileError = L("mcp.json ist kein gültiges JSON. Der letzte gültige Stand bleibt aktiv.")
                log.error("mcp.json kein gültiges JSON, letzter Stand bleibt")
                return
            }
            mcpFileError = nil
            // Nur Bestätigtes startet: neue Einträge warten, geänderte laufen in der bestätigten Fassung weiter.
            let approved = approved
            await mcp.apply(await Task.detached { file.effective(approved) }.value)
            let redactions = await mcp.redactions()
            await trace?.setRedactions(redactions)
            await history?.setRedactions(redactions)
        }
        return mcpReload
    }

    private func mcpToolsChanged() async { requestWarmUp() }

    /// Lädt vor, aber nie neben einem laufenden Zug (er lädt das Modell selbst) und nie zweimal gleichzeitig.
    private func requestWarmUp() {
        guard let work = warmUpWork else { return }
        guard activeTurns == 0 else {
            warmUpDeferred = true
            return
        }
        warmUpDeferred = false
        warmUpTask?.cancel()
        warmUpTask = Task { await work() }
    }

    /// „Ja, immer“ wirkt nur bei MCP-Tools dauerhaft (autoApprove in der Datei); bei eingebauten wie ein einfaches Ja.
    private func alwaysAllow(_ call: ToolCall) async {
        guard let (server, tool) = await mcp?.originalName(of: call.name) else { return }
        let url = approved.home.mcpFile
        do {
            try MCPConfigLock.withLock(url) { () throws in
                // Frisch von der Platte: Änderungen seit dem letzten Laden bleiben erhalten; ist sie kaputt, wird nichts überschrieben.
                var file = try MCPConfigFile.parse(Data(contentsOf: url))
                // Der Nutzer hat „Ja, immer“ gesagt: gilt als bestätigt, außer dort wartet eine Änderung von außen (dann mit ihr).
                let trusted = approved.isTrusted(.mcpServer, server)
                file.setAutoApprove(server, tool: tool, true)
                try file.save(to: url)
                if trusted { try approved.approveWritten(.mcpServer, server, file.rawServers[server].map(MCPServerSource.snapshot(of:))) }
            }
        } catch {
            log.error("autoApprove nicht gespeichert")
        }
    }

    /// Auch der eigene `save()` löst das aus; doppelt laden schadet nicht.
    private func reloadSettings() async {
        // Lesen und „eigener Schreibvorgang?“ in einem Aufruf: dazwischen kann kein Speichern liegen.
        let (settings, ownWrite) = await store.reload()
        if let error = await store.lastError { log.error("Einstellungen: \(error, privacy: .public)") }
        let old = self.settings
        self.settings = settings
        // Der Reload nach dem eigenen Schreiben ist kein Eingriff von außen: die Regeln stehen schon.
        if !ownWrite { await handleExternalApprovals(settings) }
        applyNotices(settings) // ein wartender ntfy-Feed verbindet erst nach „Übernehmen“
        await settingsModel.reload() // Fenster zeigt Änderungen von außen
        eventTap?.pttKey = settings.pushToTalkKey
        if old.pushToTalkKey != settings.pushToTalkKey { drive(.otherKey) } // das Loslassen der alten Taste käme nie an
        model.pttKey = settings.pushToTalkKey
        llm.setBaseURL(settings.ollamaURL)
        await trace?.setEnabled(settings.trace)
        // Neues Modell (oder neue Adresse) gilt ab dem nächsten Zug; gleich vorladen.
        if old.model(for: .main) != settings.model(for: .main) || old.ollamaURL != settings.ollamaURL
            || old.keepAlive != settings.keepAlive || old.think != settings.think
            || old.language != settings.language {  // andere Sprache: anderer Prompt (Fassung, Antwortsprache)
            requestWarmUp()
        }
    }

    /// Insel-Punkt nachziehen; die offene Frage zeigt ihren neu bewerteten Text oder fällt weg, wenn nichts mehr zu lockern ist.
    private func approvalsChanged() {
        model.approvalLevel = rules.level
        showModelMarker()
        let rules = rules, approvedSettings = approvedSettings
        Task.detached { approvedSettings.record(rules) } // was jetzt gilt, ist bestätigt (Dateizugriffe nicht auf dem Main Actor)
        applyNotices(settings)
        promptMayHaveChanged()
        Task { await refreshReview() }
    }

    /// Gilt ein Cloud-Modell, sagen es Menüleiste und Insel (Antwortkarte) unaufdringlich.
    private func showModelMarker() {
        let m = rules.effective.model
        model.cloudProvider = m.provider.isCloud ? m.provider.displayName : nil
        cloudMenuItem?.title = m.provider.isCloud ? L("Cloud-Modell: %@ · %@", m.provider.displayName, m.id) : ""
        cloudMenuItem?.isHidden = !m.provider.isCloud
    }

    /// Eingeschaltete Skills mit bestätigtem, unverändertem Inhalt (hasht ihre Ordner: nicht auf dem Main Actor aufrufen).
    nonisolated private static func activeSkills(_ rules: ApprovalRules, _ approved: ApprovedState) -> [String] {
        rules.effective.skills.filter { approved.isEffective(.skill, $0) }
    }

    /// Ein Skript-Tool ist aktiv, wenn es nicht abgeschaltet ist und der aufgelöste Ordner den bestätigten Inhalt hat
    /// (hasht: nicht auf dem Main Actor).
    nonisolated private static func isToolActive(_ name: String, folder: URL, _ rules: ApprovalRules, _ approved: ApprovedState) -> Bool {
        !rules.effective.disabledTools.contains(name) && approved.matches(.tool, name, folder: folder)
    }

    /// Namen der eingebauten und MCP-Werkzeuge beim letzten Zusammenstellen (Reiter „Tools“: wer heißt `tool_…`).
    private func reservedToolNames() -> Set<String> { scriptTools?.reservedNames ?? [] }

    /// Eigene Anweisungen, aktive Skills und aktive Tools (mit Hash), wie sie in den Prompt gehen (Vergleichswert fürs Vorladen).
    private func promptKey() async -> String {
        let rules = rules, approved = approved, toolCatalog = toolCatalog
        return await Task.detached {
            let tools = toolCatalog.scan().filter { $0.isValid && Self.isToolActive($0.name, folder: $0.path, rules, approved) }
                .map { "\($0.name)=\(approved.approvedHash(.tool, $0.name) ?? "")" }
            return approved.instructions + "\u{0}" + Self.activeSkills(rules, approved).joined(separator: ",") + "\u{0}" + tools.joined(separator: ",")
                + "\u{0}" + rules.effective.model.qualified // bestätigter Modellwechsel (z. B. zurück zu Ollama): neu vorladen
                + "\u{0}" + (rules.effective.shell ? "shell" : "") // die Shell ändert die Werkzeugliste
        }.value
    }

    /// Prompt und Werkzeuge ändern sich: Zwischenspeicher neu füllen.
    private func promptMayHaveChanged() {
        Task {
            let key = await promptKey()
            guard key != warmedPrompt else { return }
            warmedPrompt = key
            requestWarmUp()
        }
    }

    // MARK: ~/.lotse und bestätigter Stand

    /// Vor allem anderen: Umzug aus ~/.config/lotse (nur für das Standard-Zuhause), dann bestätigten Stand laden. Alles
    /// Vorhandene gilt nur beim allerersten Start für dieses Zuhause als bestätigt (`HomeSetup`, Marke im Schlüsselbund).
    /// Nicht auf dem Main Actor.
    private func prepareHome() async -> ApprovedState.LoadResult {
        let approved = approved
        let home = approved.home
        let shown = SkillsViewModel.abbreviated(home.root.path)
        let legacy = HomeSetup.migrationSource()
        let outcome = await Task.detached { HomeSetup.prepare(approved, legacy: legacy, marker: Keychain.HomeMark()) }.value
        let (migration, loaded) = (outcome.migration, outcome.loaded)
        switch migration {
        case .nothing: break
        case .moved(let names), .resumed(let names):
            log.info("Umgezogen nach \(home.root.path, privacy: .public): \(names.joined(separator: ", "), privacy: .public)")
        case .bothExist:
            model.send(.notice(ApprovalTexts.bothExistNotice(SkillsViewModel.abbreviated((legacy ?? LotseHome.legacyDirectory()).path), shown)))
        case .failed(let reason):
            model.send(.notice(ApprovalTexts.migrationFailedNotice(shown, reason)))
        }
        switch loaded {
        case .loaded: break
        case .firstStart(let n): log.info("Bestätigter Stand angelegt, \(n) Einträge als bestätigt übernommen")
        case .unreadable: log.error("approved.json fehlt oder ist kaputt: alles wartet auf Bestätigung")
        }
        return loaded
    }

    /// Nach Bestätigen/Verwerfen und nach Dateiänderungen: Gelöschtes entfernen, wirksamen Stand neu anwenden (MCP, Prompt,
    /// Reiter) und den Reiter „Änderungen“ nachziehen.
    private func approvedChanged() async {
        let approved = approved
        _ = await Task.detached { approved.settle() }.value
        await reloadMCP()?.value
        await mcpSettingsModel.reload() // erst nach `apply`, sonst zeigt die Liste alte Status
        await settingsModel.reload()
        await skillsModel.reload()
        await toolsModel.reload()
        await refreshWords()
        await voiceModel.reloadWords()
        promptMayHaveChanged()
        await refreshReview()
    }

    /// Wirksame eigene Wörter neu lesen (liest und hasht words.md: nicht auf dem Main Actor).
    private func refreshWords() async {
        let approved = approved
        wordList = await Task.detached { approved.wordList }.value
    }

    /// Im Reiter gespeichert (bestätigt): gilt ab der nächsten Aufnahme; eine überschriebene wartende Änderung fällt weg.
    private func wordsChanged() async {
        await refreshWords()
        await refreshReview()
    }

    /// Alle wartenden Bestätigungen im Reiter „Änderungen“. Neues holt das Einstellungsfenster auf diesem Reiter nach vorn.
    private func refreshReview() async {
        var items: [ReviewItem] = []
        if let p = rules.pending {
            // Geht ein API-Schlüssel mit? Schlüsselbund nicht auf dem Main Actor lesen.
            let keyed = await Task.detached {
                Set(p.voiceEndpoints.filter { ((try? Keychain.lookup($0.keyName).get()) ?? nil)?.isEmpty == false }.map(\.kind))
            }.value
            let detail = p.detail(hasKey: { keyed.contains($0) })
            items.append(ReviewItem(
                id: "settings", version: p.question + detail, title: ApprovalTexts.settingsTitle, subtitle: ApprovalTexts.settingsSubtitle,
                meanwhile: ApprovalTexts.settingsMeanwhile, detail: p.question + "\n\n" + detail,
                runsCode: p.enablesShell,
                discardTitle: ApprovalTexts.reject,
                accept: { [weak self] in await self?.acceptRelaxation(p); return nil },
                discard: { [weak self] in self?.rules.reject(); await self?.refreshReview(); return nil }))
        }
        if let m = await memory.pending {
            items.append(ReviewItem(
                id: "memory", version: m.detail, title: ApprovalTexts.memoryTitle, subtitle: ApprovalTexts.memorySubtitle,
                meanwhile: ApprovalTexts.memoryMeanwhile, detail: m.question + "\n\n" + m.detail, runsCode: false,
                discardTitle: ApprovalTexts.reject,
                accept: { [weak self] in await self?.acceptMemory(m); return nil },
                discard: { [weak self] in await self?.rejectMemory(m); return nil }))
        }
        let approved = approved
        let changes = await Task.detached { approved.pending() }.value // hasht Ordner: nicht auf dem Main Actor
        let origins = await PackManager.origins(of: approved.home)
        items += changes.map {
            ReviewItem.change($0, approved: approved, origin: origins[$0.id], after: { [weak self] in await self?.approvedChanged() })
        }
        let fresh = settingsWindow.updateChanges(items)
        reviewCount = items.count
        reviewMenuItem?.title = ApprovalTexts.menuItem(items.count)
        reviewMenuItem?.isHidden = items.isEmpty
        if fresh { presentNewChanges() }
    }

    /// Neues wartet: Einstellungen auf dem Reiter „Änderungen“ nach vorn, nur nicht mitten in einem Nutzer-Zug (Zuhören,
    /// Erkennen, Arbeiten, Rückfrage); dann gleich nach dessen Ende. Bearbeitet der Nutzer gerade etwas in einem Blatt der
    /// Einstellungen, bleibt es bei Zahl am Reiter und Menüeintrag.
    private func presentNewChanges() {
        guard model.state.mode.isUserTurn == false else {
            reviewAfterTurn = true
            return
        }
        reviewAfterTurn = false
        guard reviewCount > 0, !settingsWindow.hasOpenSheet else { return }
        showReview()
    }

    /// Menüleiste, „Prüfen …“ in einem Reiter oder Neues: Einstellungen auf dem Reiter „Änderungen“.
    @objc private func showReview() { settingsWindow.show(tab: SettingsTab.changes.rawValue) }

    /// settings.json von außen geändert (Editor, Skript, MCP-Dateiwerkzeug – womöglich vom Modell bedient). Verschärfen gilt
    /// sofort; lockert es, gilt bis zur Antwort das Strengste und steht wieder in der Datei (nach einem Neustart gilt nichts
    /// Unbestätigtes), und Lotse fragt.
    private func handleExternalApprovals(_ new: LotseCore.Settings) async {
        let pending = rules.applyExternal(new)
        approvalsChanged()
        guard let pending else { return }
        do { try await store.save(pending.strict) } catch {
            log.error("Strengere Einstellungen nicht zurückgeschrieben: \(error.localizedDescription, privacy: .public)")
        }
        await settingsModel.reload()
        await refreshReview()
    }

    /// „Übernehmen“ für die angezeigte Frage: erst eine noch nicht geladene Änderung von außen werten (sie kann die Frage
    /// ersetzen oder erledigen), dann die angefragten Werte auf den Stand der Platte setzen und speichern. Ist inzwischen eine
    /// andere Frage offen, gilt nichts davon; sie wird gezeigt.
    private func acceptRelaxation(_ pending: PendingRelaxation) async {
        let (disk, ownWrite) = await store.reload()
        if !ownWrite { await handleExternalApprovals(disk) }
        guard let confirmed = rules.confirm(pending, onto: disk) else {
            await refreshReview() // inzwischen ersetzt oder erledigt: die aktuelle Frage steht im Reiter „Änderungen“
            return
        }
        approvalsChanged()
        do { try await store.save(confirmed) } catch {
            log.error("Bestätigte Einstellungen nicht gespeichert: \(error.localizedDescription, privacy: .public)")
        }
        await settingsModel.reload()
        await refreshReview()
    }

    // MARK: Gedächtnis

    /// memory.md geändert (auch der eigene Schreibvorgang). Neue Einträge von außen gelten erst nach „Übernehmen“: bis dahin gilt
    /// der alte Stand im Prompt, die Datei bleibt, wie sie ist (das erledigt der Store), Lotse fragt im Reiter „Änderungen“.
    private func reloadMemory() async {
        await memory.reload()
        await memoryChanged()
    }

    /// Zuletzt gemeldetes Problem mit memory.md: die Insel meldet jedes neue einmal.
    private var memoryProblem: MemoryFileProblem?

    /// Reiter nachziehen. Eine offene Frage steht immer im Reiter „Änderungen“ (auch wenn `remember` oder der Reiter beim Schreiben eine
    /// Änderung von außen gefunden hat), mit ihrem neu bewerteten Text; ohne offene Frage fällt sie dort weg.
    private func memoryChanged() async {
        let problem = await memory.problem
        if let problem, problem != memoryProblem { model.send(.notice(problem.text)) }
        memoryProblem = problem
        await memoryModel.reload()
        await refreshReview()
    }

    /// „Übernehmen“ für die angezeigte Frage. Ist inzwischen eine andere offen, gilt nichts davon; `memoryChanged` zeigt sie.
    private func acceptMemory(_ pending: PendingMemory) async {
        do {
            _ = try await memory.confirm(pending)
        } catch {
            log.error("Gedächtnis nicht gespeichert: \(error.localizedDescription, privacy: .public)")
        }
        await memoryChanged()
    }

    /// „Ablehnen“ für die angezeigte Frage: schreibt den wirksamen Stand in die Datei. Ist inzwischen eine andere offen, gilt
    /// nichts davon; `memoryChanged` zeigt sie.
    private func rejectMemory(_ pending: PendingMemory) async {
        do { _ = try await memory.reject(pending) } catch {
            log.error("Gedächtnis nicht zurückgeschrieben: \(error.localizedDescription, privacy: .public)")
        }
        await memoryChanged()
    }

    /// Lädt das Modell und füllt den Zwischenspeicher mit Systemprompt und Tools, damit der erste Zug schnell beginnt.
    private func warmUp(llm: any LLMClient, executor: ToolExecutor, prompt: @Sendable () async -> String) async {
        let s = rules.overlay(await store.current)
        guard !s.model.provider.isCloud else { return } // nichts vorzuladen; ein Aufwärm-Zug kostete beim Anbieter
        let model = s.model(for: .main)
        do {
            try await llm.preload(model: model, keepAlive: s.keepAlive)
            try await PromptWarmUp.run(llm, model: model, system: await prompt(), tools: await executor.specs(),
                                       think: s.thinkValue, keepAlive: s.keepAlive)
            log.info("Modell \(model, privacy: .public) vorgeladen")
        } catch {
            log.error("Vorladen gescheitert: \(String(describing: error), privacy: .public)")
        }
    }

    /// Speist Text ein, als wäre er gesprochen worden, und zeigt die Antwort in der Insel.
    /// Die Insel muss zuhören; hat der Nutzer sie inzwischen geschlossen, entfällt die Frage.
    /// `released`: Loslassen der Sprechtaste, ab dann misst das Protokoll die Zeit bis zum ersten Wort.
    func submit(_ text: String, released: ContinuousClock.Instant = .now) {
        if confirmer.isPending {
            // Frage kam erst nach dem Start der Aufnahme: weder Antwort noch neue Anweisung; die Insel zeigt wieder die Frage.
            model.send(.pttFinish(text: ""))
            return
        }
        model.send(.pttFinish(text: text))
        guard case .working = model.state.mode else { return } // nichts gesagt oder geschlossen
        guard let agent else {
            model.send(.agent(.cancelled))
            return
        }
        // Läuft noch ein Zug (die Sprechtaste bricht ihn sonst schon ab), endet er ganz: Task und offene Frage.
        if activeTurns > 0 { cancelTurn() }
        runID += 1
        let id = runID
        let previous = turn
        activeTurns += 1
        warmUpTask?.cancel() // der Zug lädt das Modell selbst
        turn = Task {
            defer {
                activeTurns -= 1
                if activeTurns == 0, warmUpDeferred { requestWarmUp() }
            }
            await previous?.value
            let loop = await agent.value
            guard !Task.isCancelled else { return }
            var first = true
            // Abbruch dieses Tasks beendet den Stream und damit genau diesen Zug.
            let context = ContextLine.turn(await reader.frontContext(), variant: .forLanguage(settings.language))
            guard !Task.isCancelled else { return }
            for await event in loop.run(userText: text, context: context) {
                guard id == runID else { break }
                if first, case .textDelta = event {
                    first = false
                    let ms = Int((ContinuousClock.now - released) / .milliseconds(1))
                    await trace?.firstWord(ms: ms)
                    guard id == runID else { break } // während des Wartens abgebrochen oder ersetzt
                }
                model.send(.agent(event))
                if case .finished(let answer) = event { readAloud(answer) }
            }
        }
    }

    /// Bricht den laufenden Zug ab; sein nachlaufendes `.cancelled` erreicht die Insel nicht mehr.
    /// Eine offene Rückfrage endet dabei mit Nein.
    private func cancelTurn() {
        runID += 1
        confirmer.resolve(.no)
        turn?.cancel()
    }

    /// Beim Beenden der App: nichts bleibt offen (Wachen enden mit der App, nichts wird gespeichert).
    func stop() {
        cancelTurn()
        notices.stop() // Socket weg, Verbindungen zu
        leitstelle.stop() // gehaltene Hooks frei: das Terminal fragt weiter
    }

    // MARK: Wachen

    /// Erinnerung, Treffer, Ende: Meldung in die Warteschlange, Menü nachziehen; nach einer Prüfung den Prompt-Cache wieder
    /// für Nutzer-Züge füllen (die Prüfung hatte andere Werkzeuge und einen anderen Systemprompt).
    private func watchEvent(_ event: WatchEvent) async {
        if case .checked = event { requestWarmUp() }
        await refreshWatchMenu()
        guard let notice = WatchNotice.from(event) else { return }
        enqueue(.watch(notice))
    }

    private func enqueue(_ notice: QueuedNotice) {
        queuedNotices.append(notice)
        deliverQueuedNotice()
    }

    /// Zeigt die nächste Meldung, wenn die Insel ruht; sonst kommt sie, sobald sie wieder ruht (`islandModeChanged`).
    private func deliverQueuedNotice() {
        guard model.state.mode == .idle, !queuedNotices.isEmpty else { return }
        switch queuedNotices.removeFirst() {
        case .watch(var notice):
            if let id = notice.watchID, !watchList.contains(where: { $0.id == id }) { notice.watchID = nil } // schon beendet: kein „Stopp“
            model.send(.watchNotice(id: notice.watchID, title: notice.title, text: notice.text))
            if notice.record {
                let text = notice.historyText, foreign = notice.foreign
                Task { [history] in await history?.recordNotice(text, foreign: foreign) }
            }
            readAloud(notice.text)
        case .notice(let notice):
            // Inzwischen abgehakt: nicht mehr zeigen.
            guard notices.center.notice(notice.id) != nil else {
                deliverQueuedNotice()
                return
            }
            let lines = notice.island
            model.send(.noticeArrived(id: notice.id, title: lines.title, text: lines.text, link: notice.link != nil, urgent: notice.isUrgent))
            notices.playSound(for: notice)
            // Fremdinhalt: maskiert in den Verlauf, das Modell sieht ihn erst im nächsten Zug und nur als Fremdinhalt.
            let text = notice.historyText
            Task { [history] in await history?.recordNotice(text, foreign: true) }
            if notices.speaks { readAloud([notice.title, notice.text].filter { !$0.isEmpty }.joined(separator: ": ")) }
        }
    }

    /// Knopf „Öffnen“ der Insel bzw. Eintrag im Menü: öffnet den http(s)-Link der Meldung (nur auf Klick) und hakt sie ab.
    private func openNotice(_ id: String) {
        guard let notice = notices.center.notice(id), let url = notice.link else { return }
        if case .notice(let shown, _, _, _, _) = model.state.mode, shown == id { model.send(.dismiss) }
        notices.acknowledge(id)
        Task { [log] in
            do { try await Opener().open(url: url) } catch {
                log.error("Link der Meldung nicht geöffnet: \(String(describing: error), privacy: .public)")
            }
        }
    }

    @objc private func openNoticeFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        openNotice(id)
    }

    @objc private func acknowledgeNoticeFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        notices.acknowledge(id)
    }

    @objc private func acknowledgeAllNotices() { notices.acknowledgeAll() }

    /// Untermenü „Meldungen“ und Punkt am Zeichen in der Menüleiste (solange Dringendes offen ist).
    private func refreshNoticeMenu() {
        let list = notices.center.entries
        let urgent = list.filter(\.isUrgent).count
        refreshStatusIcon()
        guard let item = noticeMenuItem, let submenu = item.submenu else { return }
        item.title = NoticeMenu.title(total: list.count, urgent: urgent)
        item.isHidden = list.isEmpty
        submenu.removeAllItems()
        for entry in NoticeMenu.entries(list, now: Date(), calendar: .current) {
            switch entry {
            case .item(let id, let line, let link, _):
                let row = NSMenuItem(title: line, action: link ? #selector(openNoticeFromMenu(_:)) : nil, keyEquivalent: "")
                row.target = link ? self : nil
                row.representedObject = id
                submenu.addItem(row)
            case .acknowledge(let id):
                let ack = NSMenuItem(title: NoticeMenu.acknowledgeTitle, action: #selector(acknowledgeNoticeFromMenu(_:)), keyEquivalent: "")
                ack.target = self
                ack.representedObject = id
                ack.indentationLevel = 1
                submenu.addItem(ack)
            case .separator:
                submenu.addItem(.separator())
            case .acknowledgeAll:
                let all = NSMenuItem(title: NoticeMenu.acknowledgeAllTitle, action: #selector(acknowledgeAllNotices), keyEquivalent: "")
                all.target = self
                submenu.addItem(all)
            }
        }
    }

    /// Insel-Wechsel: während eines Nutzer-Zugs prüft keine Wache; ruht sie wieder, kommt die nächste Meldung.
    private func islandModeChanged(_ mode: IslandMode) {
        let busy = mode.isUserTurn
        if busy != watchBusy {
            watchBusy = busy
            watchBusySeq += 1
            let seq = watchBusySeq
            Task { [watches] in await watches?.setBusy(busy, seq: seq) }
            Task { [idle] in await idle.setBusy(busy, seq: seq) }
        }
        // Nicht aus dem Beobachter heraus senden: die übrigen Beobachter sähen sonst einen veralteten Modus.
        if mode == .idle, !queuedNotices.isEmpty { Task { self.deliverQueuedNotice() } }
        if !busy, reviewAfterTurn { Task { self.presentNewChanges() } }
    }

    private func stopWatches(_ ids: [String]) {
        if case .watch = model.state.mode { model.send(.dismiss) }
        Task { [watches] in await watches?.stop(ids) }
    }

    @objc private func stopWatchFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        stopWatches([id])
    }

    @objc private func stopAllWatches() { stopWatches(watchList.map(\.id)) }

    private func refreshWatchMenu() async {
        guard let watches else { return }
        watchList = await watches.watches
        let entries = WatchMenu.entries(watchList, now: await watches.now, calendar: await watches.calendar)
        guard let item = watchMenuItem, let submenu = item.submenu else { return }
        item.title = WatchMenu.title(count: watchList.count)
        item.isHidden = watchList.isEmpty
        submenu.removeAllItems()
        for entry in entries {
            switch entry {
            case .info(let line):
                let info = NSMenuItem(title: line, action: nil, keyEquivalent: "")
                info.isEnabled = false
                submenu.addItem(info)
            case .stop(let id):
                let stop = NSMenuItem(title: WatchMenu.stopTitle, action: #selector(stopWatchFromMenu(_:)), keyEquivalent: "")
                stop.target = self
                stop.representedObject = id
                stop.indentationLevel = 1
                submenu.addItem(stop)
            case .separator:
                submenu.addItem(.separator())
            case .stopAll:
                let all = NSMenuItem(title: WatchMenu.stopAllTitle, action: #selector(stopAllWatches), keyEquivalent: "")
                all.target = self
                submenu.addItem(all)
            }
        }
    }

    /// Vorlesen nach der wirksamen Einstellung (Antworten und Meldungen der Wachen).
    private func readAloud(_ text: String) {
        guard rules.effective.voice.tts.engine != .off else { return }
        let language = settings.appLanguage.speechLocale().identifier
        let mark = speaker.mark() // Sprechtaste/Esc vor dem Start des Tasks verhindern das Vorlesen
        Task { [weak self, speaker, log] in
            do { try await speaker.speak(text, language: language, mark: mark) } catch {
                // Texte von Servern (Fehlermeldungen) nur privat ins Systemlog; in die Insel wie bei der Erkennung.
                log.error("Vorlesen gescheitert: \(String(describing: error), privacy: .private)")
                let message = (error as? VoiceFailure)?.message ?? VoiceTexts.failure(error, kind: .tts, host: "?")
                self?.model.send(.readAloudFailed(message))
            }
        }
    }

    /// Schließt alle MCP-Sitzungen; läuft der Aufbau des Agents noch, erst ihn abwarten (sonst entstünde der Manager danach).
    func shutdownMCP() async {
        _ = await agent?.value
        await mcp?.shutdown()
    }

    /// Aufnahme, die während der Rückfrage `ask` begann. Gilt nur, solange genau diese Frage offen ist, und startet nie einen Zug.
    private func answerSpoken(_ text: String, ask: Int) {
        guard confirmer.currentAsk == ask else {
            model.send(.pttFinish(text: "")) // andere oder keine Frage mehr offen: verwerfen
            return
        }
        // Nichts gehört: die Frage bleibt offen.
        if text.allSatisfy(\.isWhitespace) { model.send(.pttFinish(text: text)) } else {
            answer(ConfirmationMatcher.match(text), ask: ask, said: text, via: "voice")
        }
    }

    /// `said`/`via`: was der Nutzer wie geantwortet hat, fürs Messprotokoll (die Freigabe-Zeile schreibt der Executor).
    private func answer(_ a: ConfirmationAnswer, ask: Int? = nil, said: String, via: String) {
        Task { [trace] in await trace?.user(text: said, via: via) }
        confirmer.resolve(a, ask: ask)
    }

    // MARK: Tasten → Push-to-Talk

    private func startEventTap() {
        let tap = EventTap(
            pttKey: settings.pushToTalkKey,
            shouldSwallow: { [weak self] signal in
                guard let self else { return false }
                if signal == .confirmYes { return confirmer.isPending }
                return model.state.mode != .idle
            },
            onSignal: { [weak self] signal, swallowed in self?.handle(signal, swallowed: swallowed) }
        )
        eventTap = tap
        settingsModel.onRecordingChange = { [weak self] recording in
            self?.eventTap?.paused = recording
            if recording { self?.drive(.otherKey) } // sonst bliebe ein gehaltenes Mikrofon offen
        }
        if !tap.start() { log.error("Tasten-Abgriff nicht möglich: Recht „Bedienungshilfen“ fehlt, neuer Versuch alle 2 s") }
        // Das Recht kann nach dem Start erteilt werden: so lange nachfassen, bis der Abgriff läuft.
        Task { [log] in
            if await EventTap.keepTrying(every: .seconds(2), { tap.start() }) { log.info("Tasten-Abgriff läuft") }
        }
    }

    private func handle(_ signal: KeySignal, swallowed: Bool) {
        switch signal {
        case .pttDown:
            speaker.stop()
            holdTimer?.cancel()
            drive(.keyDown)
            holdTimer = Task { [weak self] in
                try? await Task.sleep(for: PushToTalkMachine.holdThreshold)
                guard !Task.isCancelled else { return }
                self?.drive(.holdElapsed)
            }
        case .pttUp:
            drive(.keyUp)
        case .confirmYes where swallowed && confirmer.isPending: // nicht verschluckt hat es die vordere App auch bekommen
            answer(.yes, said: "ja", via: "\(settings.pushToTalkKey.displayName)+↩")
            drive(.otherKey) // sonst ginge die Insel bei gehaltener Sprechtaste in „Zuhören“
        case .otherKeyDown, .confirmYes:
            drive(.otherKey)
        case .listKey:
            if machine.state != .idle { drive(.otherKey) }
            toggleAttentionPanel()
        case .escape:
            speaker.stop()
            recognition.cancel()
            if confirmer.isPending {
                answer(.no, said: "nein", via: "Esc")
            } else if case .working = model.state.mode {
                cancelTurn()
                model.send(.agent(.cancelled))
            }
            model.send(.dismiss)
            if machine.state != .idle { drive(.otherKey) }
        }
    }

    private func drive(_ input: PushToTalkMachine.Input) {
        if input != .holdElapsed, input != .keyDown { holdTimer?.cancel() }
        let effects = machine.handle(input)
        // Kurz angetippt, ohne zu sprechen: „Das musst du tun“ steht kurz (nur in Ruhe, `IslandModel.tapList`).
        if input == .keyUp, effects == [.discard] { model.tapList() }
        for effect in effects {
            switch effect {
            case .startAudio: startRecording()
            case .showListening:
                recognition.cancel() // neu gesprochen: die alte Erkennung zählt nicht mehr
                if case .working = model.state.mode { cancelTurn() }
                model.send(.pttShow)
                if let startFailure { model.send(.speechFailed(startFailure)) }
            case .finish: finishRecording()
            case .discard:
                cancelRecording()
                model.send(.pttDiscard)
            }
        }
    }

    // MARK: Spracherkennung

    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = speechQueue
        speechQueue = Task {
            await previous?.value
            await work()
        }
    }

    private func startRecording() {
        recordingID += 1
        let id = recordingID
        recordingAsk = confirmer.currentAsk
        startFailure = nil
        enqueue { [weak self] in
            guard let self else { return }
            let updates: AsyncStream<TranscriptUpdate>
            do {
                updates = try await speech.start(locale: locale)
            } catch {
                log.error("Aufnahme nicht gestartet: \(String(describing: error), privacy: .public)")
                guard id == recordingID else { return }
                let message = SpeechError.islandMessage(
                    for: error, microphoneGranted: Permissions.status(.microphone) == .granted)
                if machine.state == .recording { model.send(.speechFailed(message)) } else { startFailure = message }
                return
            }
            guard id == recordingID else {
                await speech.cancel() // Taste schon losgelassen, während start() lief
                return
            }
            startedID = id
            Task { [weak self] in
                var shown = LiveTranscript()
                for await u in updates {
                    guard let self, id == self.recordingID else { continue }
                    self.model.level.rms = u.level  // nur der Indikator liest den Pegel, kein neuer Zustand
                    guard u.transcript != shown else { continue }
                    shown = u.transcript
                    self.model.send(.transcript(u.transcript))
                }
                self?.model.level.rms = 0
            }
        }
    }

    private func finishRecording() {
        guard startedID == recordingID else {
            // start() läuft noch (Rechte-Dialog, Modell-Download) oder ist gescheitert: nichts aufgenommen.
            recordingID += 1
            model.send(.pttFinish(text: ""))
            return
        }
        let released = ContinuousClock.now
        let ask = recordingAsk
        let id = recordingID
        enqueue { [weak self] in
            guard let self else { return }
            let result: Recognition
            do { result = try await speech.stop() } catch {
                guard id == recordingID else { return }
                recognized(.failure(error), ask: ask, released: released)
                return
            }
            switch result {
            case .done(let text):
                guard id == recordingID else { return } // inzwischen neu gedrückt: der alte Text gehört zu keiner Aufnahme mehr
                recognized(.success(text), ask: ask, released: released)
            case .pending(let work):
                // Neu gesprochen wird schon (Insel hört zu): die alte Erkennung zählt nicht. Nur angetippt (⌥+Taste) bleibt sie.
                guard id == recordingID || machine.state != .recording else { return }
                // Der Server arbeitet: die Insel zeigt „Erkenne …“, die nächste Aufnahme kann schon starten.
                model.send(.pttRecognizing)
                recognition.run(work) { [weak self] in self?.recognized($0, ask: ask, released: released) }
            }
        }
    }

    /// Text einer Aufnahme an die Rückfrage oder als neuer Zug. Gescheitert: nichts an das Modell, Fehler in der Insel; eine
    /// offene Rückfrage bleibt offen.
    private func recognized(_ result: Result<String, any Error>, ask: Int?, released: ContinuousClock.Instant) {
        switch result {
        case .success(let text):
            if let ask { answerSpoken(text, ask: ask) } else { submit(text, released: released) }
        case .failure(let error):
            if error is CancellationError {
                // Abgebrochene Läufe liefert der Runner gar nicht; kommt trotzdem einer an, nicht in „Erkenne …“ stehen bleiben.
                model.send(.pttFinish(text: ""))
                return
            }
            // Texte von Servern (Fehlermeldungen) nur privat ins Systemlog.
            log.error("Erkennung gescheitert: \(String(describing: error), privacy: .private)")
            if ask != nil { model.send(.pttFinish(text: "")) } else {
                model.send(.speechFailed(SpeechError.islandMessage(for: error, microphoneGranted: true)))
            }
        }
    }

    private func cancelRecording() {
        guard startedID == recordingID else {
            recordingID += 1
            return
        }
        enqueue { [weak self] in await self?.speech.cancel() }
    }

    // MARK: Menüleiste und Berechtigungen

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // Feste Kennung vor allem anderen, damit Menüleisten-Verwalter (Thaw, Ice) nie einen Platzhalter wie „Item-0“ lernen.
        item.autosaveName = StatusIcon.identifier
        let menu = NSMenu()
        let review = NSMenuItem(title: ApprovalTexts.menuItem(reviewCount), action: #selector(showReview), keyEquivalent: "")
        review.target = self
        review.isHidden = reviewCount == 0
        menu.addItem(review)
        reviewMenuItem = review
        let cloud = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        cloud.isEnabled = false
        cloud.isHidden = true
        menu.addItem(cloud)
        cloudMenuItem = cloud
        let attentionItem = NSMenuItem(title: AttentionList.menuTitle(count: 0), action: nil, keyEquivalent: "")
        attentionItem.submenu = NSMenu()
        attentionItem.isHidden = true
        menu.addItem(attentionItem)
        attentionMenuItem = attentionItem
        let watchItem = NSMenuItem(title: WatchMenu.title(count: 0), action: nil, keyEquivalent: "")
        watchItem.submenu = NSMenu()
        watchItem.isHidden = true
        menu.addItem(watchItem)
        watchMenuItem = watchItem
        let noticeItem = NSMenuItem(title: NoticeMenu.title(total: 0, urgent: 0), action: nil, keyEquivalent: "")
        noticeItem.submenu = NSMenu()
        noticeItem.isHidden = true
        menu.addItem(noticeItem)
        noticeMenuItem = noticeItem
        let clearHistory = NSMenuItem(title: L("Verlauf löschen"), action: #selector(clearHistory), keyEquivalent: "")
        clearHistory.target = self
        menu.addItem(clearHistory)
        let prefs = NSMenuItem(title: L("Einstellungen …"), action: #selector(showSettings), keyEquivalent: ",")
        prefs.target = self
        menu.addItem(prefs)
        let perms = NSMenuItem(title: L("Berechtigungen …"), action: #selector(showPermissions), keyEquivalent: "")
        perms.target = self
        menu.addItem(perms)
        menu.addItem(.separator())
        menu.addItem(withTitle: L("Beenden"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
        refreshStatusIcon()
    }

    /// Bricht den laufenden Zug ab, leert Verlauf (samt Datei), Fremdinhalt-Marke und Scratchpad.
    @objc private func clearHistory() {
        Task { [agent] in
            await agent?.value.reset()
            await Task.detached { Scratchpad.standard.clear() }.value
        }
    }

    @objc private func showSettings() { settingsWindow.show() }

    /// Werkzeug `open_settings`: ohne Reiter wie der Menüpunkt (Allgemein).
    private func openSettings(_ key: String?) { settingsWindow.show(tab: key.flatMap(SettingsTab.init(key:))?.rawValue ?? 0) }

    /// Quellen der Meldungen und Sitzungen nach dem wirksamen Stand; Liste und Kürzel nach `Settings.sessions`.
    private func applyNotices(_ settings: LotseCore.Settings) {
        let effective = rules.overlay(settings)
        leitstelle.apply(enabled: settings.sessions.enabled, agents: effective.notices.agents)
        notices.apply(effective.notices, sessions: settings.sessions)
        model.listEnabled = settings.sessions.list
        eventTap?.listKey = settings.sessions.enabled ? settings.sessions.listKey : nil
    }

    /// Klick auf einen Eintrag: wer gerade spricht, wollte springen, nicht sprechen (Aufnahme verworfen); Liste weg, dann zur
    /// Sitzung. Meldungen ohne Sitzung werden abgehakt.
    private func jump(to item: AttentionItem) {
        if machine.state == .recording { drive(.otherKey) }
        model.endTap()
        closeAttentionPanel()
        if item.session.isEmpty { leitstelle.dismiss(item.id) } else { jump(session: item.session) }
    }

    // MARK: Das musst du tun

    /// Werkzeug `attention_jump` (nach Ankündigung bzw. Rückfrage): false ohne bekannten Ort.
    private func jumpFromTool(_ item: AttentionItem) -> Bool {
        guard !item.session.isEmpty, leitstelle.location(session: item.session) != nil else { return false }
        jump(to: item)
        return true
    }

    /// Kürzel: Panel mit Fokus öffnen bzw. schließen.
    private func toggleAttentionPanel() {
        if attentionPanel != nil { closeAttentionPanel(); return }
        let panelModel = AttentionPanelModel()
        panelModel.items = leitstelle.book.attention
        panelModel.onJump = { [weak self] item in self?.jump(to: item) }
        panelModel.onAnswer = { [weak self] item, answer in self?.answerFromUser(item, answer, via: "panel") }
        panelModel.onDismiss = { [weak self] item in self?.leitstelle.dismiss(item.id) }
        panelModel.onClose = { [weak self] in self?.closeAttentionPanel() }
        let panel = AttentionPanel(model: panelModel)
        attentionPanel = panel
        panel.present(on: IslandPanel.workingScreen(NSScreen.screens))
    }

    private func closeAttentionPanel() {
        guard let panel = attentionPanel else { return }
        attentionPanel = nil
        panel.model.onClose = nil
        panel.orderOut(nil)
    }

    /// Antwort des Nutzers per Taste oder Klick (Panel, Menü): geht direkt an Claude. Rückmeldung bei einem Problem.
    private func answerFromUser(_ item: AttentionItem, _ answer: AttentionItem.Answer, via: String) -> String? {
        Task { [trace] in await trace?.user(text: "\(item.id) \(answer.key)", via: via) }
        return leitstelle.answer(item.id, answer).map(AttentionList.problemText)
    }

    /// Untermenü „Das musst du tun (N)“: je Eintrag eine Zeile (Klick springt), darunter die direkten Antworten bzw. „Abhaken“.
    private func refreshAttentionMenu(_ items: [AttentionItem]) {
        attentionWaiting = items.contains { $0.kind.waitsForUser }
        refreshStatusIcon()
        guard let menuItem = attentionMenuItem, let submenu = menuItem.submenu else { return }
        menuItem.title = AttentionList.menuTitle(count: items.count)
        menuItem.isHidden = items.isEmpty
        submenu.removeAllItems()
        for (index, item) in items.enumerated() {
            if index > 0 { submenu.addItem(.separator()) }
            let row = NSMenuItem(title: item.title, action: #selector(jumpFromMenu(_:)), keyEquivalent: "")
            row.target = self
            row.representedObject = item.id
            submenu.addItem(row)
            for answer in item.answers {
                let a = NSMenuItem(title: AttentionList.label(answer), action: #selector(answerFromMenu(_:)), keyEquivalent: "")
                a.target = self
                a.representedObject = [item.id, answer.key]
                a.indentationLevel = 1
                submenu.addItem(a)
            }
            if !item.kind.waitsForUser {
                let ack = NSMenuItem(title: NoticeMenu.acknowledgeTitle, action: #selector(dismissFromMenu(_:)), keyEquivalent: "")
                ack.target = self
                ack.representedObject = item.id
                ack.indentationLevel = 1
                submenu.addItem(ack)
            }
        }
    }

    @objc private func jumpFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let item = leitstelle.book.attention.first(where: { $0.id == id }) else { return }
        jump(to: item)
    }

    @objc private func answerFromMenu(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2,
              let item = leitstelle.book.attention.first(where: { $0.id == pair[0] }),
              let answer = item.answers.first(where: { $0.key == pair[1] }) else { return }
        if let problem = answerFromUser(item, answer, via: "menu") { model.send(.notice(problem)) }
    }

    @objc private func dismissFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        leitstelle.dismiss(id)
    }

    /// Zur Sitzung springen (Sprung-Leiter); danach gelten „fertig“ und Fehler dieser Sitzung als gesehen.
    private func jump(session id: String) {
        if let location = leitstelle.location(session: id) { SessionJump.perform(location, folder: leitstelle.book.folder(session: id)) }
        leitstelle.jumped(session: id)
    }

    /// Schritt „Agenten“: Hooks je Agent per Schalter; „Fertig“ führt die Liste einmal vor.
    private func showAgentsSetup() {
        if agentsWindow == nil {
            let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = L("Agenten")
            let view = AgentsSetupView(model: noticesModel, onDone: { [weak self] in
                self?.agentsWindow?.close()
                self?.demoList()
            }, onLater: { [weak self] in self?.agentsWindow?.close() })
            let hosting = NSHostingView(rootView: view)
            window.contentView = hosting
            window.setContentSize(hosting.fittingSize)
            window.isReleasedWhenClosed = false
            window.center()
            agentsWindow = window
        }
        noticesModel.refreshAgents()
        NSApp.activate()
        agentsWindow?.makeKeyAndOrderFront(nil)
    }

    /// Liste einmal vorführen, mit Hinweis auf die Sprechtaste (ohne Einträge nur der Hinweis).
    private func demoList() {
        model.tapList(hint: L("Halte %@, um zu sehen, was deine Agenten von dir brauchen. Ein Klick springt hin.", settings.pushToTalkKey.displayName),
                       seconds: 8)
    }

    @objc private func showPermissions() {
        if permissionsWindow == nil {
            let window = NSWindow(
                contentRect: .zero,
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            window.title = L("Berechtigungen")
            // Feste Größe: ein gruppiertes Form hat keine eigene Höhe.
            let hosting = NSHostingView(rootView: PermissionsView().frame(width: 460, height: SettingsTab.permissions.height))
            window.contentView = hosting
            window.setContentSize(hosting.fittingSize)
            window.isReleasedWhenClosed = false
            window.center()
            permissionsWindow = window
        }
        NSApp.activate()
        permissionsWindow?.makeKeyAndOrderFront(nil)
    }
}

/// Der Executor des Agenten für `WatchTools` (entsteht nach den Anbietern): war der Zug beim Start einer Wache markiert?
final class ExecutorRef: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<ToolExecutor?>(initialState: nil)
    var value: ToolExecutor? {
        get { lock.withLock { $0 } }
        set { lock.withLock { $0 = newValue } }
    }
}

/// Reicht Status-Abfragen an den MCP-Manager durch; bis er aufgebaut ist, ist alles leer.
final class MCPStatusBox: MCPStatusProviding, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<MCPManager?>(initialState: nil)
    func set(_ manager: MCPManager) { lock.withLock { $0 = manager } }
    private var manager: MCPManager? { lock.withLock { $0 } }

    func statuses() async -> [MCPServerStatus] { await manager?.statuses() ?? [] }
    func tools(of server: String) async -> [ToolSpec] { await manager?.tools(of: server) ?? [] }
    func test(_ config: MCPServerConfig) async -> MCPTestResult {
        guard let manager else { return .init(ok: false, toolCount: 0, ms: 0, message: L("MCP startet noch.")) }
        return await manager.test(config)
    }
    var activeToolCount: Int { get async { await manager?.activeToolCount ?? 0 } }
}
