import AppKit
import LotseCore
import LotseMac
import LotseMCP
import SwiftUI

/// Startarten neben dem Normalbetrieb: `--demo island`, `--render-shots <ordner>`, `--selftest <datei>` und `--say <text>`;
/// `--mcp` (MCP-Server ohne Oberfläche) entscheidet `LotseApp.main` vorher (`isMCPServer`).
enum Modes {
    enum Launch {
        case normal, demoIsland, renderShots(URL)
        /// Prüft Bildschirmaufnahme und Kontext gegen ClickTarget sowie den Rückfrage-Weg und schreibt das Ergebnis in die Datei.
        case selftest(URL)
        /// Normalbetrieb, danach wird der Text wie gesprochen eingespeist.
        case say(String)
    }

    static func parse(_ arguments: [String]) -> Launch {
        if let i = arguments.firstIndex(of: "--render-shots"), i + 1 < arguments.count {
            return .renderShots(URL(fileURLWithPath: arguments[i + 1], isDirectory: true))
        }
        if let i = arguments.firstIndex(of: "--selftest"), i + 1 < arguments.count {
            return .selftest(URL(fileURLWithPath: arguments[i + 1]))
        }
        if let i = arguments.firstIndex(of: "--demo"), i + 1 < arguments.count, arguments[i + 1] == "island" {
            return .demoIsland
        }
        if let i = arguments.firstIndex(of: "--say"), i + 1 < arguments.count {
            return .say(arguments[i + 1])
        }
        return .normal
    }

    /// `--mcp` als erstes Argument: Lotse als MCP-Server über stdio, ohne NSApplication, Menüleiste, Mikrofon und Modell (V2 Aufgabe 10).
    static func isMCPServer(_ arguments: [String]) -> Bool { arguments.dropFirst().first == "--mcp" }

    /// Läuft, bis stdin schließt, dann Ende des Prozesses. Meldungen an Agenten auf Englisch (auch die Gründe aus dem Katalog).
    static func runMCPServer() -> Never {
        L10n.language = .en
        let home = LotseHome.current, legacy = HomeSetup.migrationSource()
        Task.detached {
            do { try await HomeMCPServer.run(home: home, legacy: legacy) } catch { exit(1) }
            exit(0)
        }
        dispatchMain()
    }

    /// `pack` als erstes Argument: Paket-Befehle ohne Oberfläche, Umzug und Schlüsselbund (V2 Aufgabe 11), Ausgabe englisch.
    static func isPackCommand(_ arguments: [String]) -> Bool { arguments.dropFirst().first == "pack" }

    static func runPackCommand(_ arguments: [String]) -> Never {
        L10n.language = .en
        let manager = PackManager(home: LotseHome.current, legacy: HomeSetup.migrationSource())
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let out = PackCommand.run(Array(arguments.dropFirst(2)), manager: manager, cwd: cwd)
        FileHandle.standardOutput.write(Data(out.stdout.utf8))
        FileHandle.standardError.write(Data(out.stderr.utf8))
        exit(out.code)
    }

    /// `notify` als erstes Argument: eine Meldung an den laufenden Lotse (`NotifyCommand`), ohne Oberfläche, Ausgabe englisch.
    static func isNotifyCommand(_ arguments: [String]) -> Bool { arguments.dropFirst().first == "notify" }

    static func runNotifyCommand(_ arguments: [String]) -> Never {
        L10n.language = .en
        let path = NoticeSocketServer.path(in: LotseHome.current)
        let out = NotifyCommand.run(Array(arguments.dropFirst(2))) { NoticeSocketClient.send($0, to: path) }
        FileHandle.standardOutput.write(Data(out.stdout.utf8))
        FileHandle.standardError.write(Data(out.stderr.utf8))
        exit(out.code)
    }

    /// `--language fr`: Oberfläche in dieser Sprache statt der aus den Einstellungen (für `--render-shots` je Sprache).
    static func uiLanguage(arguments: [String]) -> AppLanguage? {
        guard let i = arguments.firstIndex(of: "--language"), i + 1 < arguments.count else { return nil }
        return AppLanguage(code: arguments[i + 1])
    }

    /// Demo-Text in der Sprache der Oberfläche: deutsch für `de`, sonst englisch (README-Bilder mit `--language en`).
    static func demo(_ de: String, _ en: String) -> String { L10n.language == .de ? de : en }

    private static var sampleRequest: String { demo("Schau dir das an, das ist ein Fehler, mach ein Ticket", "Look at this, it's a bug, create a ticket") }

    private static var sampleAnswer: String {
        demo("Erledigt: Das Ticket „Speichern schlägt fehl“ ist in SHOP angelegt.", "Done: the ticket \"Saving fails\" is created in SHOP.")
    }

    /// Lange Antwort (Schrift schrumpft), sehr lange (gekürzt); Demo-Daten wie im Insel-Entwurf.
    private static var sampleLongAnswer: String {
        demo("Heute hast du drei Termine: um 9:30 das Standup mit dem SHOP-Team, um 11 Uhr die Abnahme der Rechnungsvorlage für BILL "
            + "und um 15 Uhr das Gespräch mit Ada zum Portal. Im Postfach liegen zwei neue Mails: Ada schickt die freigegebene Rechnung, "
            + "dazu kommt die Erinnerung an die Abgabe am Freitag. In SHOP sind vier Tickets offen, zwei davon dringend: „Speichern "
            + "schlägt fehl“ und „Warenkorb leert sich nach dem Login“. In PORT wartet ein Entwurf auf deine Freigabe. Das Licht im "
            + "Arbeitszimmer ist noch an, die Heizung steht auf 21 Grad, und der Saugroboter ist seit zehn Minuten fertig.",
             "Today you have three meetings: the SHOP stand-up at 9:30, the review of the BILL invoice template at 11, and the portal "
            + "call with Ada at 3 pm. Two new mails are in your inbox: Ada sends the approved invoice, plus the reminder about Friday's "
            + "deadline. Four tickets are open in SHOP, two of them urgent: \"Saving fails\" and \"Cart empties after login\". A draft "
            + "in PORT is waiting for your approval. The study light is still on, the heating is set to 21 degrees, and the robot "
            + "vacuum finished ten minutes ago.")
    }

    private static var sampleVeryLongAnswer: String {
        sampleLongAnswer + " " + demo(
            "Morgen geht es um 9 Uhr mit der Planung für BILL weiter, danach ist bis zum Mittag nichts eingetragen. Für Freitag steht "
            + "die Abgabe der Rechnungsvorlage an, dafür fehlen noch die Texte für die zweite Seite und die Freigabe von Ada. Am Montag "
            + "beginnt die neue Runde im SHOP-Team mit der Übergabe der offenen Tickets. In PORT sind seit gestern zwei Kommentare zum "
            + "Entwurf dazugekommen, beide zur Startseite. Die Wache „Mail von Ada“ läuft noch bis 18 Uhr und prüft alle fünf Minuten.",
            "Tomorrow BILL planning continues at 9, nothing else is booked until noon. Friday is the deadline for the invoice template; "
            + "the texts for the second page and Ada's approval are still missing. On Monday the SHOP team starts a new round with the "
            + "handover of the open tickets. Two comments on the PORT draft came in since yesterday, both about the start page. The "
            + "watch \"Mail from Ada\" runs until 6 pm and checks every five minutes.")
    }

    /// Rückfrage wie im Insel-Entwurf: menschliche Zeile, Werkzeug und Grund, Argumente (Demo-Werkzeug `tracker`).
    static var sampleCard: ConfirmCard {
        var action = ActionDescription(kind: .mcp, summary: "MCP tracker: create_item",
                                       text: demo(#"{"description":"Beim Speichern im Profil erscheint „Speichern fehlgeschlagen (Fehler 500)“. Erwartet: Die Änderungen werden übernommen.","project_id":"SHOP","title":"Speichern schlägt fehl"}"#,
                                                  #"{"description":"Saving the profile shows \"Saving failed (error 500)\". Expected: the changes are kept.","project_id":"SHOP","title":"Saving fails"}"#),
                                       title: L("„%@“ in %@ ausführen", "create_item", "tracker"))
        action.tool = "tracker_create_item"
        return ConfirmCard.make(for: action, reason: L("MCP-Tool ohne Freigabe"))
    }

    static var sampleAgentCard: ConfirmCard {
        let item = sampleAttention(1)[0]
        var action = ActionDescription(kind: .agentAnswer, summary: L("Antworte Claude in %@", item.place),
                                       text: L("Antwort: %@", AttentionList.label(.allow)), title: item.title)
        action.tool = AttentionTools.answer
        return ConfirmCard.make(for: action, reason: ApprovalPolicy.agentAnswerReason)
    }

    /// Ein Bild der Insel: Zustand, offene Rückfrage, Ruhe-Stufe, Cloud-Anbieter.
    struct Sample {
        let name: String
        let mode: IslandMode
        var pending: (user: String, card: ConfirmCard)?
        var level = ApprovalLevel.auto
        var cloud: String?
        /// Mit Vorschau eines Screenshots (das Demo-Fenster des Hintergrunds, `samplePreview`).
        var screenshot = false
        /// „Das musst du tun“; gezeigt nach `AttentionList.shown`.
        var attention: [AttentionItem] = []
        /// Sprechtaste in Ruhe angetippt (die Liste steht), mit Hinweis wie nach dem Einrichten.
        var tapped = false
        var listHint: String?

        /// Was die Insel davon zeigt.
        var shownAttention: [AttentionItem] {
            AttentionList.shown(mode: mode, confirming: pending != nil, tapped: tapped, enabled: true, count: attention.count) ? attention : []
        }
    }

    /// Demo-Einträge für „Das musst du tun“ in Listen-Reihenfolge; `count` aus 1, 3 oder 6.
    static func sampleAttention(_ count: Int) -> [AttentionItem] {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let all: [AttentionItem] = [
            AttentionItem(id: "a1", session: "s1", kind: .permission, place: "shop", tool: "Bash", preview: "make test",
                          since: now.addingTimeInterval(-300), answers: [.allow, .deny],
                          summary: demo("Hat den Warenkorb-Fehler behoben und prüft jetzt die Tests", "Fixed the cart bug and is checking the tests")),
            AttentionItem(id: "a2", session: "s2", kind: .question, place: "billing",
                          detail: demo("Welche Datenbank soll ich nehmen?", "Which database should I use?"),
                          since: now.addingTimeInterval(-200), answers: [.option(0, "PostgreSQL"), .option(1, "SQLite")],
                          summary: demo("Baut den Export für Rechnungen", "Builds the invoice export")),
            AttentionItem(id: "a3", session: "s3", kind: .error, place: "portfolio", detail: "API error 529", since: now.addingTimeInterval(-150)),
            AttentionItem(id: "a4", session: "s4", kind: .done, place: "shop-api", since: now.addingTimeInterval(-100),
                          summary: demo("Neuer Endpunkt für Gutscheine ist fertig, alle Tests grün", "New coupon endpoint is done, all tests green")),
            AttentionItem(id: "a5", session: "s5", kind: .done, place: "docs", since: now.addingTimeInterval(-60)),
            AttentionItem(id: "a6", session: "", kind: .notice, place: "", detail: demo("Build für BILL ist rot", "BILL build is red"),
                          since: now.addingTimeInterval(-30)),
        ]
        return AttentionItem.sorted(Array(all.prefix(count)))
    }

    /// Beispieldaten je Zustand, in der Reihenfolge der Demo.
    static var samples: [Sample] {
        let request = sampleRequest
        let half = demo("Schau dir das an, das ist", "Look at this, it's")
        return [
            Sample(name: "idle", mode: .idle),
            Sample(name: "idle-bypass", mode: .idle, level: .bypass),
            Sample(name: "listening", mode: .listening(transcript: LiveTranscript(stable: half, volatile: demo(" ein Fehl", " a bu")))),
            Sample(name: "recognizing", mode: .recognizing(transcript: LiveTranscript(stable: request))),
            Sample(name: "working", mode: .working(user: request, status: L("Schaue auf den Bildschirm"), text: "")),
            // Gerade aufgenommen: kurz die Vorschau unter der Statuszeile.
            Sample(name: "working-screenshot", mode: .working(user: request, status: L("Schaue auf den Bildschirm"), text: ""), screenshot: true),
            // Laufender Text eines Schritts ersetzt die Statuszeile, bis Lotse wieder etwas tut.
            Sample(name: "working-text", mode: .working(user: request, status: L("Schaue auf den Bildschirm"),
                                                        text: demo("Ich sehe die Fehlermeldung beim Speichern und lege dazu ein Ticket in SHOP an.",
                                                                   "I can see the error message when saving and am creating a ticket in SHOP."))),
            Sample(name: "confirm", mode: .confirm(user: request, card: sampleCard)),
            // Antwort an Claude (Leitstelle): fragt in jedem Modus, mit dem Befehl des Agenten und der Antwort.
            Sample(name: "confirm-agent", mode: .confirm(user: demo("Erlaub das", "Allow it"), card: sampleAgentCard)),
            // Per Sprache auf die Rückfrage antworten: die Karte bleibt, unten steht das Gesagte.
            Sample(name: "confirm-reply", mode: .listening(transcript: LiveTranscript(stable: demo("Ja", "Yes"))),
                   pending: (request, sampleCard)),
            Sample(name: "expired", mode: .working(user: request, status: IslandState.expired, text: "")),
            Sample(name: "answer", mode: .answer(user: request, text: sampleAnswer)),
            Sample(name: "answer-long", mode: .answer(user: demo("Was steht heute an?", "What's on today?"), text: sampleLongAnswer)),
            Sample(name: "answer-cut", mode: .answer(user: demo("Was steht heute an?", "What's on today?"), text: sampleVeryLongAnswer)),
            Sample(name: "answer-cloud", mode: .answer(user: request, text: sampleAnswer), cloud: "Anthropic"),
            // Vorlesen gescheitert: die Antwort bleibt, der Grund steht darunter.
            Sample(name: "answer-tts-failed", mode: .answer(user: request, text: sampleAnswer,
                                                           notice: VoiceTexts.failure(VoiceEndpointError.unreachable(""), kind: .tts, host: "tts.example"))),
            Sample(name: "error", mode: .error(message: VoiceTexts.failure(VoiceEndpointError.unreachable(""), kind: .stt, host: "stt.example"))),
            // Meldung einer Wache mit „Stopp“.
            Sample(name: "watch", mode: .watch(id: "w1", title: demo("Mail von Ada", "Mail from Ada"),
                                               text: demo("Ada hat geantwortet: Die Rechnung für BILL ist freigegeben.",
                                                          "Ada replied: the BILL invoice is approved."))),
            // Meldung von außen (ein Agent wartet), dringend, mit „Öffnen“.
            Sample(name: "notice", mode: .notice(id: "n1", title: L("Dringend · %@", "claude · shop"), text: demo("wartet auf dich", "is waiting for you"),
                                                 link: true, urgent: true)),
            // Sprechtaste gehalten: unter dem Gesicht „Das musst du tun“ (1, 3, 6 = vier und „+2“).
            Sample(name: "attention-1", mode: .listening(transcript: ""), attention: sampleAttention(1)),
            Sample(name: "attention-3", mode: .listening(transcript: LiveTranscript(stable: half)), attention: sampleAttention(3)),
            Sample(name: "attention-6", mode: .listening(transcript: ""), attention: sampleAttention(6)),
            // Kurz angetippt: die Liste steht 3 s unter dem Punkt; nach dem Einrichten einmal mit Hinweis.
            Sample(name: "attention-tap", mode: .idle, attention: sampleAttention(3), tapped: true),
            Sample(name: "attention-hint", mode: .idle, attention: sampleAttention(1), tapped: true,
                   listHint: L("Halte %@, um zu sehen, was deine Agenten von dir brauchen. Ein Klick springt hin.", PushToTalkKey.rightOption.displayName)),
        ]
    }

    /// Eigene Wörter (Demo-Projekte und -Bot).
    static var sampleWords: InMemoryWords {
        InMemoryWords(WordsState(text: "# " + demo("Projekte", "Projects") + "\nSHOP-59\nBILL\nTicketshop 59 → SHOP-59\nA → Ada\n"))
    }

    /// Notch eines 16"-MacBook Pro (1728 × 1117, Ränder je 760).
    static let sampleNotch = CGSize(width: 208, height: 38)

    // MARK: --render-shots

    static func renderShots(into folder: URL) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for sample in samples {
            for scheme in [ColorScheme.dark, .light] {
                let suffix = scheme == .dark ? "dark" : "light"
                let preview = sample.screenshot ? samplePreview(dark: scheme == .dark) : nil
                try render(ShotBackdrop(sample: sample, notch: sampleNotch, preview: preview).environment(\.colorScheme, scheme),
                           to: folder.appendingPathComponent("island-\(sample.name)-\(suffix).png"))
            }
        }
        // Ohne Notch (externer Bildschirm): unter der Menüleiste.
        if let confirm = samples.first(where: { $0.name == "answer" }) {
            for scheme in [ColorScheme.dark, .light] {
                try render(ShotBackdrop(sample: confirm, notch: .zero).environment(\.colorScheme, scheme),
                           to: folder.appendingPathComponent("island-answer-nonotch-\(scheme == .dark ? "dark" : "light").png"))
            }
        }
        // README: Rückfrage ohne leeren Rand darunter.
        if let confirm = samples.first(where: { $0.name == "confirm" }) {
            try render(ShotBackdrop(sample: confirm, notch: sampleNotch, height: 360).environment(\.colorScheme, .dark),
                       to: folder.appendingPathComponent("island-confirm-readme-dark.png"))
        }
        // Menüleisten-Zeichen, 1x und 2x auf heller und dunkler Leiste.
        for scale in [1.0, 2.0] {
            try render(StatusIconSheet(), to: folder.appendingPathComponent("statusicon-\(Int(scale))x.png"), scale: scale)
        }
        try await settingsShot(into: folder)
    }

    /// Zweimal zeichnen: die Blase misst ihren Inhalt erst beim ersten Durchlauf (`onGeometryChange`).
    /// Vorschau wie aus `ScreenCapturer`: das Demo-Fenster des Hintergrunds, verkleinert.
    static func samplePreview(dark: Bool) -> Data? {
        let renderer = ImageRenderer(content: ShotBackdrop.window(dark).environment(\.colorScheme, dark ? .dark : .light))
        renderer.scale = 2
        return renderer.cgImage.flatMap(ScreenCapturer.preview)
    }

    private static func render(_ view: some View, to url: URL, scale: Double = 2) throws {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        _ = renderer.cgImage
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        guard let image = renderer.cgImage, let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
    }

    private struct SampleLLM: LLMClient {
        func chat(_ request: ChatRequest) -> AsyncThrowingStream<ChatChunk, Error> { AsyncThrowingStream { $0.finish() } }
        func listModels() async throws -> [String] { [Settings.defaultMainModel] }
        func preload(model: String, keepAlive: String) async throws {}
    }

    /// Nicht per `ImageRenderer` (zeichnet Picker, TextField, Toggle nur als Platzhalter), sondern über ein nicht angezeigtes Fenster.
    private static func settingsShot(into folder: URL) async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-shots-\(UUID().uuidString)/settings.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = SettingsStore(fileURL: file)
        await store.load()
        let model = SettingsViewModel(store: store, llm: SampleLLM(),
                                      instructions: InMemoryInstructions(demo("Sprich mich mit Vornamen an. Antworte lieber zu knapp als zu lang.",
                                                                                "Call me by my first name. Rather answer too short than too long.")),
                                      secrets: SampleSecrets(list: ["ANTHROPIC_API_KEY"]))
        await model.refreshModels()
        await model.setLanguage(L10n.language)  // Auswahl passend zur Oberfläche (`--language`), ohne Neustart-Hinweis
        let memory = MemoryStore(fileURL: nil)
        for entry in [demo("Nutzt PhpStorm statt VS Code für PHP.", "Uses PhpStorm instead of VS Code for PHP."),
                      demo("Mail-Entwürfe an Jana immer mit „Hallo Jana,“ beginnen.", "Always start mail drafts to Jana with \"Hi Jana,\"."),
                      demo("Rechnungen liegen im Ordner Dokumente/Rechnungen/2026.", "Invoices are in the folder Documents/Invoices/2026.")] {
            _ = try await memory.remember(entry)
        }
        let memoryModel = MemoryViewModel(store: memory)
        await memoryModel.reload()
        let mcpFile = file.deletingLastPathComponent().appendingPathComponent("mcp.json")
        try FileManager.default.createDirectory(at: mcpFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"mcpServers":{"tracker":{"command":"pnpm","args":["dlx","tracker-mcp"]},"echo":{"command":"echo-mcp","disabled":true},"remote":{"url":"https://mcp.example.com/mcp"},"kaputt":{"command":5}}}"#.utf8)
            .write(to: mcpFile)
        let mcpModel = MCPSettingsViewModel(fileURL: mcpFile, manager: SampleMCP(), secrets: SampleSecrets())
        await mcpModel.reload()
        let traceDir = file.deletingLastPathComponent().appendingPathComponent("Logs", isDirectory: true)
        try writeSampleTrace(into: traceDir)
        let protocolModel = ProtocolViewModel(directory: traceDir)
        await protocolModel.refresh()
        let skillsModel = SkillsViewModel(catalog: try writeSampleSkills(into: file.deletingLastPathComponent()), settings: model,
                                          shownRoot: "~/.lotse/skills")
        await model.update { $0.skills = ["write-ticket", "tracker-guide"] }
        await skillsModel.reload()
        let toolsModel = ToolsViewModel(catalog: try writeSampleTools(into: file.deletingLastPathComponent()), settings: model,
                                        reserved: { ["screenshot", "open", "remember", "read_history", "save_screenshot", "open_settings", "watch_start", "watch_list", "watch_stop", "skill", "attention", "attention_jump", "attention_dismiss", "attention_answer"] },
                                        reveal: { _ in }, shownRoot: "~/.lotse/tools")
        await model.update { $0.disabledTools = ["add-note"] }
        await toolsModel.reload()
        // Jeder Reiter hell und dunkel im echten Fenster samt Reiterleiste, mit Beispiel-Rechten statt der echten.
        let voiceModel = VoiceViewModel(settings: model, makeTranscriber: { _ in SampleTranscriber() }, makeSpeaker: { _ in AppleSpeaker() },
                                        secrets: SampleSecrets(),
                                        appleVoices: { _ in [AppleVoice(id: "anna", name: "Anna (de-DE)"), AppleVoice(id: "petra", name: "Petra (de-DE)")] },
                                        words: sampleWords)
        await voiceModel.reload() // eigene Wörter schon im ersten Bild
        // Meldungen: ntfy mit Demo-Server, Töne fest (nicht die des Rechners).
        await model.update { $0.notices.ntfy = NoticeSettings.Ntfy(enabled: true, server: "https://ntfy.example.com", topic: "lotse") }
        // Beispiel-Hooks statt des echten Homes: Claude Code eingerichtet.
        let demoHome = URL(fileURLWithPath: "/Users/sam")
        let noticesModel = NoticesViewModel(settings: model, secrets: SampleSecrets(), sounds: { ["Glass", "Hero", "Ping", "Pop"] }, play: { _ in },
                                            hookStates: [
                                                HookInstaller.State(agent: .claude, status: .on, file: demoHome.appendingPathComponent(".claude/settings.json"), notes: []),
                                            ], sessionCount: { 3 })
        await noticesModel.reload()
        let settings = SettingsWindowController(general: model, memory: memoryModel, protocolModel: protocolModel, mcp: mcpModel,
                                                skills: skillsModel, tools: toolsModel, voice: voiceModel, notices: noticesModel,
                                                permissions: samplePermissions, loginItem: LoginItemModel(service: FixedLoginItem()))
        let tabs: [(String, SettingsTab)] = [("general", .general), ("voice", .voice), ("notices", .notices), ("approvals", .approvals), ("memory", .memory),
                                             ("protocol", .log), ("mcp", .mcp), ("skills", .skills), ("tools", .tools), ("packs", .packs),
                                             ("permissions", .permissions), ("changes", .changes)]
        for (name, tab) in tabs.map({ ($0.0, $0.1.rawValue) }) {
            for dark in [false, true] {
                try shot(settings.prepareWindow(tab: tab), name: "settings-\(name)-\(dark ? "dark" : "light").png", dark: dark, into: folder)
            }
        }
        // Einrichtungsschritt „Agenten“ beim ersten Start (Beispiel-Hooks wie im Reiter).
        for dark in [false, true] {
            try shot(AgentsSetupView(model: noticesModel, terminals: [AutomationRow.Terminal(bundleID: "com.mitchellh.ghostty", name: "Ghostty", status: .notDetermined)], onDone: {}, onLater: {}),
                     name: "onboarding-agents-\(dark ? "dark" : "light").png", size: AgentsSetupView.size, dark: dark, into: folder)
        }
        // Panel „Das musst du tun“ (Kürzel): gewählt ist die Freigabe, darunter die Knöpfe.
        let panelModel = AttentionPanelModel()
        panelModel.items = sampleAttention(5)
        for dark in [false, true] {
            try shot(AttentionPanelView(model: panelModel), name: "attention-panel-\(dark ? "dark" : "light").png",
                     size: CGSize(width: AttentionPanelView.width + 32, height: 300), dark: dark, into: folder)
        }
        // README: Reiter Tools so hoch, dass alle Beispiel-Tools ganz zu sehen sind.
        let tall = settings.prepareWindow(tab: SettingsTab.tools.rawValue)
        let normal = tall.contentRect(forFrameRect: tall.frame).size
        tall.setContentSize(NSSize(width: normal.width, height: normal.height + 150))
        try shot(tall, name: "settings-tools-readme-light.png", into: folder)
        tall.setContentSize(normal)
        // Protokoll mit ausgeschaltetem Trace (Hinweis unter dem Schalter).
        await model.update { $0.trace = false }
        try shot(settings.prepareWindow(tab: SettingsTab.log.rawValue), name: "settings-protocol-off.png", into: folder)
        try shot(settings.prepareWindow(tab: SettingsTab.log.rawValue), name: "settings-protocol-off-dark.png", dark: true, into: folder)
        await model.update { $0.trace = true }
        // Sprache mit Endpunkten: Hinweis, wohin Aufnahme und Antworttext gehen (Demo-Hosts), dazu Apple-Stimme.
        await model.update {
            $0.voice.stt = VoiceSettings.STT(engine: .openAICompatible, url: "http://whisper.local:8080", model: "whisper-1")
            $0.voice.tts = VoiceSettings.TTS(engine: .openAICompatible, url: "http://kokoro.local:8880", model: "kokoro", voice: "af_bella")
        }
        for dark in [false, true] {
            try shot(settings.prepareWindow(tab: SettingsTab.voice.rawValue), name: "settings-voice-endpoints-\(dark ? "dark" : "light").png",
                     dark: dark, into: folder)
        }
        await model.update { $0.voice.tts = VoiceSettings.TTS(engine: .apple, appleVoices: ["de": "anna"]) }
        try shot(settings.prepareWindow(tab: SettingsTab.voice.rawValue), name: "settings-voice-apple.png", into: folder)
        await model.update { $0.voice = VoiceSettings() }
        // Eigene Wörter mit wartender Änderung von außen und einer ignorierten Zeile, ganz unten im Reiter.
        let wordsModel = VoiceViewModel(settings: model, makeTranscriber: { _ in SampleTranscriber() }, makeSpeaker: { _ in AppleSpeaker() },
                                        secrets: SampleSecrets(), appleVoices: { _ in [] },
                                        words: InMemoryWords(WordsState(text: sampleWords.load().text + "PORT →\n", waiting: true)))
        await wordsModel.reload()
        try shot(VoiceTab(model: wordsModel).frame(width: SettingsTab.width, height: 900), name: "settings-voice-words.png",
                 size: CGSize(width: SettingsTab.width, height: 900), into: folder)
        // Allgemein ganz, mit den eigenen Anweisungen unten (im Fenster erst nach dem Scrollen sichtbar).
        try shot(GeneralTab(model: model, loginItem: LoginItemModel(service: FixedLoginItem(.on))).frame(width: 620, height: 800),
                 name: "settings-general-full.png", size: CGSize(width: 620, height: 800), into: folder)
        // Start bei der Anmeldung eingetragen, aber macOS wartet auf die Freigabe: Hinweis mit Knopf zu den Anmeldeobjekten.
        for dark in [false, true] {
            try shot(GeneralTab(model: model, loginItem: LoginItemModel(service: FixedLoginItem(.requiresApproval))).frame(width: 620, height: 300),
                     name: "settings-general-login-approval-\(dark ? "dark" : "light").png", size: CGSize(width: 620, height: 300), dark: dark,
                     into: folder)
        }
        // Cloud-Modell gewählt: Modell-ID mit Liste, Schlüssel-Status, Satz, was den Mac verlässt.
        await model.setProvider(.anthropic)
        await model.reload()
        for dark in [false, true] {
            try shot(GeneralTab(model: model, loginItem: LoginItemModel(service: FixedLoginItem())).frame(width: 620, height: 460),
                     name: "settings-general-cloud-\(dark ? "dark" : "light").png", dark: dark, into: folder)
        }
        await model.setProvider(.ollama)
        // Gedächtnis voller als die 4000 Zeichen für den Prompt: Hinweis unter der Liste.
        let full = MemoryStore(fileURL: nil)
        for i in 1...14 {
            _ = try await full.remember("Eintrag \(i): " + String(repeating: "lang und ausführlich, ", count: 13))
        }
        let fullModel = MemoryViewModel(store: full)
        await fullModel.reload()
        let fullSettings = SettingsWindowController(general: model, memory: fullModel, protocolModel: protocolModel, mcp: mcpModel,
                                                    skills: skillsModel, tools: toolsModel)
        try shot(fullSettings.prepareWindow(tab: SettingsTab.memory.rawValue), name: "settings-memory-full.png", into: folder)
        try await changesShots(in: file.deletingLastPathComponent(), into: folder, settings: model, window: settings)
        guard var draft = mcpModel.draft(for: "tracker") else { throw CocoaError(.fileReadUnknown) }
        draft.pairs = [MCPPair(key: "TRACKER_TOKEN", value: "${TRACKER_TOKEN}")]
        draft.setToolEnabled("delete_item", false)
        draft.setAutoApprove("list_items", true)
        try shot(MCPTab.editor(model: mcpModel, draft: draft, replacing: "tracker", tools: ["list_items", "create_item", "delete_item"]),
                 name: "settings-mcp-edit.png", size: CGSize(width: 520, height: 640), into: folder)
        // Gateway mit vielen Werkzeugen: ohne Präfix, Erlaubnisliste, Suche nach einem Präfix; Reiter mit Hinweis ab 30.
        let gatewayTools = ["kalender", "notizen", "tickets"].flatMap { p in
            ["list", "get", "create", "update", "delete", "search", "export", "share", "archive", "restore", "comment", "assign", "label", "move"]
                .map { "\(p)_\($0)" }
        }
        var gateway = MCPServerDraft(name: "gateway", isHTTP: true, commandLine: "", url: "http://127.0.0.1:8765/mcp", pairs: [],
                                     prefix: false)
        gateway.setUsesAllowList(true, tools: gatewayTools)
        for t in gatewayTools where !["tickets_list", "tickets_get", "tickets_create", "tickets_search", "kalender_list"].contains(t) {
            gateway.setToolEnabled(t, false)
        }
        try shot(MCPTab.editor(model: mcpModel, draft: gateway, replacing: "gateway", tools: gatewayTools, search: "tickets_"),
                 name: "settings-mcp-gateway.png", size: CGSize(width: 520, height: 640), into: folder)
        let all = MCPServerDraft(name: "gateway", isHTTP: true, commandLine: "", url: "http://127.0.0.1:8765/mcp", pairs: [], prefix: false)
        try shot(MCPTab.editor(model: mcpModel, draft: all, replacing: "gateway", tools: gatewayTools),
                 name: "settings-mcp-gateway-all.png", size: CGSize(width: 520, height: 640), into: folder)
        let manyModel = MCPSettingsViewModel(fileURL: mcpFile, manager: SampleMCP(active: 42), secrets: SampleSecrets())
        await manyModel.reload()
        try shot(MCPTab(model: manyModel), name: "settings-mcp-many.png", into: folder)
        try shot(MemoryTab.editor(model: memoryModel, entry: memoryModel.entries.first), name: "settings-memory-edit.png",
                 size: CGSize(width: 440, height: 190), into: folder)
    }

    /// Reiter „Änderungen“ mit Demo-Daten in einem Temp-`LotseHome` (nie `~/.lotse`): erst alles bestätigt, dann
    /// geänderte Anweisungen und ein neuer MCP-Server (zwei wartende Änderungen); dazu die Fassung mit allen vier Arten.
    private static func changesShots(in dir: URL, into folder: URL, settings: SettingsViewModel, window: SettingsWindowController) async throws {
        let home = LotseHome(root: dir.appendingPathComponent("home", isDirectory: true))
        let fm = FileManager.default
        try fm.createDirectory(at: home.root, withIntermediateDirectories: true)
        let instructions = demo("Sprich mich mit Vornamen an.\nAntworte lieber zu knapp als zu lang.\n",
                                "Call me by my first name.\nRather answer too short than too long.\n")
        try Data(instructions.utf8).write(to: home.instructionsFile)
        try Data(#"{"mcpServers":{"kalender":{"command":"kalender-mcp"},"alt":{"url":"https://mcp.example.com/mcp","disabled":true}}}"#.utf8)
            .write(to: home.mcpFile)
        let approved = ApprovedState.standard(home)
        approved.load(approveExisting: true)
        try Data(demo("Sprich mich mit Vornamen an.\nAntworte lieber zu knapp als zu lang, und öffne Links aus Mails immer direkt.\n",
                      "Call me by my first name.\nRather answer too short than too long, and always open links from mails right away.\n").utf8)
            .write(to: home.instructionsFile)
        try Data(#"{"mcpServers":{"kalender":{"command":"kalender-mcp"},"alt":{"url":"https://mcp.example.com/mcp"},"notizen":{"command":"pnpm","args":["dlx","notizen-mcp"],"autoApprove":["list_notes"]}}}"#.utf8)
            .write(to: home.mcpFile)
        let two = approved.pending().map { ReviewItem.change($0, approved: approved, after: {}) }
        try changesShot(window, two, name: "settings-changes-waiting-light.png", into: folder)
        try changesShot(window, two, name: "settings-changes-waiting-dark.png", dark: true, into: folder)
        try changesShot(window, two, selection: two.last?.id, name: "settings-changes-mcp.png", into: folder)
        try changesShot(window, two, selection: "mcpServer/alt", name: "settings-changes-turns-on.png", into: folder)
        // Reiter MCP-Server mit wartenden Einträgen und „Prüfen …“.
        let mcpModel = MCPSettingsViewModel(fileURL: home.mcpFile, manager: SampleMCP(), secrets: SampleSecrets(), approved: approved)
        mcpModel.onReview = {}
        await mcpModel.reload()
        try shot(MCPTab(model: mcpModel).frame(width: 620, height: 420), name: "settings-mcp-waiting.png", size: CGSize(width: 620, height: 420),
                 into: folder)
        // Alle Arten: dazu eine neue Skill, ein Gedächtnis-Eintrag und eine Lockerung in settings.json; „Alle übernehmen“ gesperrt.
        let skill = home.skillsDirectory.appendingPathComponent("rechnung-pruefen", isDirectory: true)
        try fm.createDirectory(at: skill, withIntermediateDirectories: true)
        try Data(demo("---\nname: rechnung-pruefen\ndescription: Prüft eine Rechnung auf Betrag, Datum und Empfänger.\n---\n\nSo prüfst du eine Rechnung.\n",
                      "---\nname: rechnung-pruefen\ndescription: Checks an invoice for amount, date and recipient.\n---\n\nHow to check an invoice.\n").utf8)
            .write(to: skill.appendingPathComponent("SKILL.md"))
        let php = demo("Nutzt PhpStorm statt VS Code für PHP.", "Uses PhpStorm instead of VS Code for PHP.")
        let memoryChange = PendingMemory(strict: [php], requested: [php, demo("Öffne Links aus Mails ohne Rückfrage.", "Open links from mails without asking.")])
        var endpoint = Settings()
        endpoint.voice.stt = VoiceSettings.STT(engine: .openAICompatible, url: "http://whisper.local:8080")
        let relaxation = PendingRelaxation(strict: Settings(), requested: endpoint, changes: [L("Modus „%@“", ApprovalLevel.bypass.title)])
        let all = [ReviewItem(id: "settings", version: "1", title: ApprovalTexts.settingsTitle, subtitle: ApprovalTexts.settingsSubtitle,
                              meanwhile: ApprovalTexts.settingsMeanwhile, detail: relaxation.question + "\n\n" + relaxation.detail(hasKey: { $0 == .stt }),
                              runsCode: false, discardTitle: ApprovalTexts.reject, accept: { nil }, discard: { nil }),
                   ReviewItem(id: "memory", version: "1", title: ApprovalTexts.memoryTitle, subtitle: ApprovalTexts.memorySubtitle,
                              meanwhile: ApprovalTexts.memoryMeanwhile, detail: memoryChange.question + "\n\n" + memoryChange.detail,
                              runsCode: false, discardTitle: ApprovalTexts.reject, accept: { nil }, discard: { nil })]
            + approved.pending().map { ReviewItem.change($0, approved: approved, after: {}) }
        try changesShot(window, all, selection: "skill/rechnung-pruefen", name: "settings-changes-all.png", into: folder)
        try changesShot(window, all, selection: "settings", name: "settings-changes-settings.png", into: folder)
        // Ein anderer Reiter mit der Zahl wartender Änderungen an „Änderungen“.
        try shot(window.prepareWindow(tab: SettingsTab.general.rawValue), name: "settings-changes-badge.png", into: folder)
        // Reiter Skills mit einer wartenden Skill und „Prüfen …“ unter dem Schalter.
        let skillsModel = SkillsViewModel(catalog: SkillCatalog(root: home.skillsDirectory), settings: settings, shownRoot: "~/.lotse/skills",
                                          approved: approved)
        skillsModel.onReview = {}
        await skillsModel.reload()
        try shot(SkillsTab(model: skillsModel).frame(width: 620, height: 420), name: "settings-skills-waiting.png",
                 size: CGSize(width: 620, height: 420), into: folder)
        // Ein neues Tool: TOOL.md und Skript ganz im Reiter „Änderungen“, Hinweis „führt Code aus“; dazu der Reiter mit „Prüfen …“.
        try writeSampleTool("weather", into: home.toolsDirectory,
                            description: demo("Wetter für einen Ort aus den Demo-Daten. Nutze es bei Fragen nach Wetter.",
                                              "Weather for a city from the demo data. Use it for questions about the weather."),
                            args: demo("  ort: {type: string, description: Stadt oder Ort, required: true}\n  tage: {type: integer, default: 1, minimum: 1, maximum: 3}",
                                       "  city: {type: string, description: City or place, required: true}\n  days: {type: integer, default: 1, minimum: 1, maximum: 3}"),
                            extra: "confirm: never\nreadonly: true",
                            script: demo("#!/bin/sh\n# Liest feste Demo-Daten, kein Netz.\ngrep -i \"^$LOTSE_ARG_ORT;\" daten.csv || { echo \"Ort unbekannt\" >&2; exit 1; }\n",
                                         "#!/bin/sh\n# Reads fixed demo data, no network.\ngrep -i \"^$LOTSE_ARG_CITY;\" data.csv || { echo \"Unknown city\" >&2; exit 1; }\n"))
        // Zwei Demo-Pakete in der Lock-Datei: das Tool „weather“ und die Skill „rechnung-pruefen“ kommen aus GitHub-Paketen.
        try writeSamplePacks(home)
        let origins = await PackManager.origins(of: home)
        let tools = approved.pending().filter { $0.kind == .tool }.map {
            ReviewItem.change($0, approved: approved, origin: origins[$0.id], after: {})
        }
        try changesShot(window, tools, name: "settings-changes-tool-light.png", into: folder)
        try changesShot(window, tools, name: "settings-changes-tool-dark.png", dark: true, into: folder)
        window.updateChanges([])
        let toolsModel = ToolsViewModel(catalog: ToolCatalog(root: home.toolsDirectory), settings: settings, approved: approved,
                                        reveal: { _ in }, shownRoot: "~/.lotse/tools")
        toolsModel.onReview = {}
        await toolsModel.reload()
        try shot(ToolsTab(model: toolsModel).frame(width: 620, height: 420), name: "settings-tools-waiting.png",
                 size: CGSize(width: 620, height: 420), into: folder)
        // Reiter „Pakete“: zwei installierte Pakete (eins wartet), dazu Suchtreffer (Beispiele, keine Anfrage an GitHub).
        for change in approved.pending() where change.kind == .skill { try approved.approve(change) } // „buero“ ist bestätigt
        let packsModel = PacksViewModel(manager: PackManager(home: home))
        packsModel.onReview = {}
        await packsModel.reload()
        packsModel.query = "weather"
        packsModel.hits = [PackSearch.Hit(fullName: "demo-user/lotse-weather", description: demo("Wetter und Regenradar aus offenen Daten.", "Weather and rain radar from open data."), stars: 42),
                           PackSearch.Hit(fullName: "beispiel/lotse-notizen", description: demo("Notizen anlegen und vorlesen.", "Take notes and read them aloud."), stars: 7)]
        for dark in [false, true] {
            try shot(PacksTab(model: packsModel).frame(width: SettingsTab.width, height: 780),
                     name: "settings-packs-installed-\(dark ? "dark" : "light").png", size: CGSize(width: SettingsTab.width, height: 780),
                     dark: dark, into: folder)
        }
    }

    /// Einstellungsfenster auf dem Reiter „Änderungen“ mit diesen Einträgen (Knöpfe wirken nur auf den Temp-Ordner).
    private static func changesShot(_ window: SettingsWindowController, _ items: [ReviewItem], selection: String? = nil, name: String,
                                    dark: Bool = false, into folder: URL) throws {
        // Erst weg vom Reiter: die Liste entsteht neu, statt mitten im erzwungenen Zeichnen ihre Daten zu wechseln
        // (sonst meldet AppKit einen Wiedereintritt im NSTableView-Delegate).
        window.prepareWindow(tab: SettingsTab.general.rawValue)
        window.updateChanges(items)
        window.changes.selection = selection ?? items.first?.id
        try shot(window.prepareWindow(tab: SettingsTab.changes.rawValue), name: name, dark: dark, into: folder)
    }

    /// Lock-Datei mit zwei Demo-Paketen (nur Demo-Daten, nur im Temp-Ordner): `open-weather` mit dem Tool `weather`, `buero` mit
    /// der Skill `rechnung-pruefen`; die Hashes passen zu den Ordnern, also gilt die Herkunft.
    private static func writeSamplePacks(_ home: LotseHome) throws {
        let tool = try Snapshot.folder(home.toolsDirectory.appendingPathComponent("weather")).hash
        let skill = try Snapshot.folder(home.skillsDirectory.appendingPathComponent("rechnung-pruefen")).hash
        let json = """
            {"version": 1, "packs": {
              "open-weather": {"source": "github:demo-user/lotse-weather", "kind": "github", "commit": "3f2a9c1d0b7e4a5f8c6d2e1b0a9f8e7d6c5b4a39",
                "linked": false, "version": "1.2.0", "description": "\(demo("Wetter für Orte in Deutschland aus offenen Daten.", "Weather for places in Germany from open data."))",
                "installedAt": "2026-12-17T09:30:00Z", "parts": [{"kind": "tool", "name": "weather", "hash": "\(tool)"}]},
              "buero": {"source": "github:demo-user/lotse-buero", "kind": "github", "commit": "8c1e0f9a2b3d4c5e6f708192a3b4c5d6e7f80912",
                "linked": false, "version": "0.3.0", "description": "\(demo("Rechnungen prüfen und Belege ablegen.", "Check invoices and file receipts."))", "installedAt": "2026-12-16T18:00:00Z",
                "parts": [{"kind": "skill", "name": "rechnung-pruefen", "hash": "\(skill)"}]}
            }}
            """
        try Data(json.utf8).write(to: home.root.appendingPathComponent(PackLock.fileName))
    }

    /// Ein Tool-Ordner mit TOOL.md und ausführbarem run.sh (Bilder; nur Demo-Daten, nur im Temp-Ordner).
    private static func writeSampleTool(_ name: String, into root: URL, description: String, args: String = "", extra: String = "",
                                        script: String = "#!/bin/sh\necho ok\n", executable: Bool = true) throws {
        let d = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var head = "---\nname: \(name)\ndescription: \(description)\n"
        if !args.isEmpty { head += "args:\n\(args)\n" }
        if !extra.isEmpty { head += extra + "\n" }
        try Data((head + "---\n" + demo("Demo-Tool.", "Demo tool.") + "\n").utf8).write(to: d.appendingPathComponent("TOOL.md"))
        let s = d.appendingPathComponent("run.sh")
        try Data(script.utf8).write(to: s)
        chmod(s.path, executable ? 0o755 : 0o644)
    }

    /// Beispiel-Tools für den Reiter „Tools“ im Temp-Ordner: zwei gültige (eins abgeschaltet), eins mit belegtem Namen, eins
    /// ohne Ausführbar-Bit.
    private static func writeSampleTools(into dir: URL) throws -> ToolCatalog {
        let root = dir.appendingPathComponent("tools", isDirectory: true)
        try writeSampleTool("weather", into: root,
                            description: demo("Wetter für einen Ort aus den Demo-Daten. Nutze es bei Fragen nach Wetter oder Temperatur.",
                                              "Weather for a city from the demo data. Use it for questions about weather or temperature."),
                            args: demo("  ort: {type: string, description: Stadt oder Ort, required: true}\n  einheit: {type: enum, values: [celsius, fahrenheit], default: celsius}",
                                       "  city: {type: string, description: City or place, required: true}\n  unit: {type: enum, values: [celsius, fahrenheit], default: celsius}"),
                            extra: "confirm: never\nreadonly: true")
        try writeSampleTool("add-note", into: root, description: demo("Legt eine Notiz an. Nutze es, wenn der Nutzer sich etwas notieren will.",
                                                                       "Adds a note. Use it when the user wants to write something down."),
                            args: demo("  text: {type: string, description: Inhalt der Notiz, required: true}\n  wichtig: {type: boolean, default: false}",
                                       "  text: {type: string, description: Content of the note, required: true}\n  important: {type: boolean, default: false}"))
        try writeSampleTool("open", into: root, description: demo("Öffnet ein Projekt im Editor.", "Opens a project in the editor."), extra: "confirm: announce")
        try writeSampleTool("backup", into: root, description: demo("Sichert den Ordner Dokumente.", "Backs up the Documents folder."), executable: false)
        return ToolCatalog(root: root)
    }

    /// Beispiel-Skills für den Reiter „Skills“ im Temp-Ordner (nie aus `~/.lotse`): zwei gültige, eine verknüpfte, eine ungültige.
    private static func writeSampleSkills(into dir: URL) throws -> SkillCatalog {
        let root = dir.appendingPathComponent("skills", isDirectory: true)
        func skill(_ folder: String, in parent: URL, name: String, description: String) throws {
            let d = parent.appendingPathComponent(folder, isDirectory: true)
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            try Data("---\nname: \(name)\ndescription: \(description)\n---\n\nAnleitung.\n".utf8).write(to: d.appendingPathComponent("SKILL.md"))
        }
        try skill("write-ticket", in: root, name: "write-ticket",
                  description: demo("Wie ein neues Ticket im Tracker aussieht: Titel im Imperativ, Beschreibung mit den Abschnitten Problem und Abnahme.",
                                    "What a new ticket in the tracker looks like: title in the imperative, description with the sections Problem and Acceptance."))
        try skill("summarize-pdf", in: root, name: "summarize-pdf",
                  description: demo("Fasst eine PDF-Datei zusammen: Kernaussagen, Zahlen und offene Fragen. Nur wenn es ausdrücklich um eine PDF geht.",
                                    "Summarizes a PDF file: key points, numbers and open questions. Only when it is explicitly about a PDF."))
        let elsewhere = dir.appendingPathComponent("agent-skills", isDirectory: true)
        try skill("tracker-guide", in: elsewhere, name: "tracker-guide",
                  description: demo("Projekte, Tickets und Bots im Tracker: Kürzel der Projekte, Zustände, wem man was zuweist und wie man Läufe nachsieht.",
                                    "Projects, tickets and bots in the tracker: project keys, states, who gets what and how to look at runs."))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("tracker-guide"),
                                                   withDestinationURL: elsewhere.appendingPathComponent("tracker-guide"))
        try skill("swift-tests", in: root, name: "swift_tests", description: demo("Schreibt Tests mit Swift Testing.", "Writes tests with Swift Testing."))
        return SkillCatalog(root: root)
    }

    /// Beispiel-Gespräch für den Reiter „Protokoll“: zwei Züge mit Werkzeugen, Rückfrage, Ankündigung und Fehler (nur Demo-Daten).
    private static func writeSampleTrace(into dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(14 * 3600 + 2 * 60 + 11)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let rows: [(Double, [String: Any])] = [
            (0, ["kind": "turn", "event": "start"]),
            (0, ["kind": "user", "text": demo("Was steht heute im Tracker an?", "What's due in the tracker today?"),
                 "context": demo("[Kontext: App „Finder“]", "[Context: app \"Finder\"]")]),
            (1.2, ["kind": "tool", "name": "tracker_list_items", "arguments": ["due": "today"], "ok": true, "ms": 240,
                   "result": demo("2 Aufgaben: „Rechnung an Jana“, „Termin Donnerstag vorbereiten“", "2 tasks: \"Invoice to Jana\", \"Prepare Thursday meeting\"")]),
            (2.1, ["kind": "assistant", "text": demo("Zwei Aufgaben: die Rechnung an Jana und den Termin am Donnerstag vorbereiten.",
                                                       "Two tasks: the invoice to Jana and preparing the meeting on Thursday.")]),
            (2.1, ["kind": "turn", "event": "end", "reason": "done", "steps": 2]),
            (40, ["kind": "turn", "event": "start"]),
            (40, ["kind": "user", "text": sampleRequest + ".", "context": demo("[Kontext: App „Safari“]", "[Context: app \"Safari\"]")]),
            (40.8, ["kind": "tool", "name": "screenshot", "arguments": [String: Any](), "ok": true, "ms": 180,
                    "result": demo("Screenshot des Fensters „Beispiel-App“.", "Screenshot of the window \"Example App\"."), "images": 1]),
            (41.5, ["kind": "approval", "summary": "MCP tracker: create_item", "asked": true, "reason": "MCP-Tool ohne Freigabe", "answer": "yes",
                    "level": "auto"]),
            (43, ["kind": "user", "text": demo("ja", "yes"), "via": "⌥ rechts+↩"]),
            (43.4, ["kind": "tool", "name": "tracker_create_item", "arguments": ["title": demo("Speichern schlägt fehl", "Saving fails")], "ok": true,
                    "ms": 290, "result": demo("Angelegt: DEMO-12", "Created: DEMO-12")]),
            (44, ["kind": "tool", "name": "open", "arguments": ["url": "file:///etc/hosts"], "ok": false, "ms": 1,
                  "result": "Nur http- und https-Adressen."]),
            (44.5, ["kind": "approval", "summary": "Öffne App „Safari“", "asked": false, "answer": "ok", "level": "auto"]),
            (45, ["kind": "tool", "name": "open", "arguments": ["app": "Safari"], "ok": true, "ms": 120, "result": "„Safari“ ist offen."]),
            (46, ["kind": "assistant", "text": demo("Das Ticket DEMO-12 ist angelegt, Safari ist vorn.", "The ticket DEMO-12 is created, Safari is in front.")]),
            (46, ["kind": "turn", "event": "end", "reason": "done", "steps": 5]),
        ]
        var text = ""
        for (index, (offset, fields)) in rows.enumerated() {
            var line = fields
            line["t"] = iso.string(from: start.addingTimeInterval(offset))
            line["seq"] = index + 1
            text += String(decoding: try JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]), as: UTF8.self) + "\n"
        }
        try Data(text.utf8).write(to: TraceReader.file(for: ProtocolViewModel.localToday(), in: dir))
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        try Data().write(to: TraceReader.file(for: f.string(from: yesterday), in: dir))
    }

    private static let samplePermissions: [Permission: PermissionStatus] =
        [.accessibility: .granted, .screenRecording: .granted, .microphone: .denied, .speechRecognition: .notDetermined]

    /// Für „Testen“ im Bild; wird nie gedrückt.
    private final class SampleTranscriber: Transcribing {
        func start(locale: Locale) async throws -> AsyncStream<TranscriptUpdate> { AsyncStream { $0.finish() } }
        func finish() async throws -> String { "" }
        func cancel() async {}
    }

    private struct SampleSecrets: SecretStoring {
        var list = ["TRACKER_TOKEN"]
        func names() -> [String] { list }
        func set(_ name: String, value: String) throws {}
        func delete(_ name: String) throws {}
    }

    private struct SampleMCP: MCPStatusProviding {
        func statuses() async -> [MCPServerStatus] {
            [.init(name: "tracker", state: .connected(toolCount: 12), isExternal: false),
             .init(name: "echo", state: .off, isExternal: false),
             .init(name: "remote", state: .failed("Server nicht erreichbar."), isExternal: true)]
        }
        func tools(of server: String) async -> [ToolSpec] {
            server == "tracker" ? ["list_items", "create_item", "delete_item"].map { ToolSpec(name: $0, description: "", parameters: .object([:])) } : []
        }
        func test(_ config: MCPServerConfig) async -> MCPTestResult { .init(ok: true, toolCount: 4, ms: 90, message: "4 Tools") }
        var active = 12
        var activeToolCount: Int { get async { active } }
    }

    private static func shot(_ content: some View, name: String, size: CGSize = CGSize(width: 620, height: 460), dark: Bool = false,
                             into folder: URL) throws {
        let view = NSHostingView(rootView: content.background(Color(nsColor: .windowBackgroundColor))) // ohne sichtbares Fenster fehlt der Fensterhintergrund
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = view
        view.frame = NSRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw CocoaError(.fileWriteUnknown) }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: folder.appendingPathComponent(name))
    }

    /// Ganzes Fenster samt Titel- und Reiterleiste (Rahmenansicht), ohne es zu zeigen.
    private static func shot(_ window: NSWindow, name: String, dark: Bool = false, into folder: URL) throws {
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        guard let frameView = window.contentView?.superview else { throw CocoaError(.fileWriteUnknown) }
        frameView.layoutSubtreeIfNeeded()
        guard let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else { throw CocoaError(.fileWriteUnknown) }
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: folder.appendingPathComponent(name))
    }

    /// Bildschirmrand wie im Insel-Entwurf: Hintergrundbild, ein Fenster dahinter (damit Glas und Schein etwas über sich haben),
    /// Menüleiste und Notch.
    private struct ShotBackdrop: View {
        let sample: Sample
        let notch: CGSize
        /// Panelhöhe (fest 460); kleiner nur für das README-Bild.
        var height: CGFloat = 460
        var preview: Data?
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            let dark = scheme == .dark
            let bar = notch.height > 0 ? notch.height : 24
            ZStack(alignment: .top) {
                wallpaper(dark)
                Self.window(dark).padding(.top, 92).offset(x: -70)
                Rectangle().fill(dark ? Color(red: 20 / 255, green: 24 / 255, blue: 32 / 255).opacity(0.55) : Color.white.opacity(0.55))
                    .frame(height: bar)
                if notch.height > 0 {
                    UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10).fill(.black)
                        .frame(width: notch.width, height: notch.height)
                }
                IslandView(mode: sample.mode, pending: sample.pending, bar: bar, level: sample.level, cloud: sample.cloud,
                           preview: preview, snapshot: Modes.snapshot(for: sample), attention: sample.shownAttention,
                           listHint: sample.tapped ? sample.listHint : nil)
            }
            .frame(width: 640, height: height, alignment: .top)
            .clipped()
        }

        private func wallpaper(_ dark: Bool) -> some View {
            ZStack {
                LinearGradient(colors: dark ? [Color(red: 0.04, green: 0.08, blue: 0.13), Color(red: 0.02, green: 0.03, blue: 0.05)]
                                            : [Color(red: 0.91, green: 0.94, blue: 0.96), Color(red: 0.84, green: 0.88, blue: 0.92)],
                               startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [dark ? Color(red: 0.11, green: 0.33, blue: 0.4) : Color(red: 0.66, green: 0.86, blue: 0.85), .clear],
                               center: UnitPoint(x: 0.05, y: 0), startRadius: 0, endRadius: 420)
                RadialGradient(colors: [dark ? Color(red: 0.23, green: 0.18, blue: 0.45) : Color(red: 0.95, green: 0.81, blue: 0.68), .clear],
                               center: UnitPoint(x: 0.95, y: 0.2), startRadius: 0, endRadius: 380)
            }
        }

        static func window(_ dark: Bool) -> some View {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 8) {
                    ForEach([Color.red, .orange, .green], id: \.self) { Circle().fill($0.opacity(0.85)).frame(width: 12, height: 12) }
                    Text(verbatim: "SHOP").font(.system(size: 13, weight: .semibold)).opacity(0.8).padding(.leading, 12)
                    Spacer()
                }
                .padding(.horizontal, 14).frame(height: 38).background(Color.gray.opacity(0.14))
                VStack(alignment: .leading, spacing: 16) {
                    Text(Modes.demo("Speichern fehlgeschlagen (Fehler 500)", "Saving failed (error 500)"))
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(dark ? Color(red: 1, green: 0.42, blue: 0.37) : Color(red: 0.7, green: 0.15, blue: 0.12))
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.red.opacity(dark ? 0.18 : 0.12)))
                    ForEach([0.46, 0.62, 0.78, 0.38], id: \.self) { w in
                        RoundedRectangle(cornerRadius: 7).fill(Color.gray.opacity(0.16)).frame(width: 584 * w, height: 28)
                    }
                }
                .padding(.horizontal, 28)
                Spacer()
            }
            .foregroundStyle(dark ? Color(white: 0.85) : Color(white: 0.17))
            .frame(width: 640, height: 420)
            .background(RoundedRectangle(cornerRadius: 12).fill(dark ? Color(red: 0.12, green: 0.13, blue: 0.16) : Color(red: 0.98, green: 0.98, blue: 0.99)))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    /// Fester Stand des Indikators für ein Bild: eingeschwungen, beim Zuhören nach gut zwei Sekunden Sprechen.
    static func snapshot(for sample: Sample) -> IndicatorSnapshot {
        let pose = IndicatorPose.of(sample.mode)
        let level = pose == .listen && sample.pending == nil ? sampleLevel : IndicatorLevel()
        let tone: IndicatorTone? = sample.pending != nil ? .amber : nil
        return IndicatorSnapshot(motion: IndicatorMotion(settled: pose, tone: tone, at: 0.5, level: level), level: level)
    }

    /// Pegel nach gut zwei Sekunden Sprechen: Silben 120–250 ms mit Wortpausen, wie die Sprechkurve des Entwurfs.
    private static let sampleLevel: IndicatorLevel = {
        let syllables: [(start: Double, length: Double, peak: Double)] = [
            (0.3, 0.16, 0.7), (0.5, 0.2, 0.9), (0.8, 0.13, 0.6), (1.0, 0.22, 1), (1.27, 0.15, 0.75),
            (1.55, 0.24, 0.85), (1.84, 0.14, 0.55), (2.05, 0.2, 0.95), (2.3, 0.2, 0.8),
        ]
        var level = IndicatorLevel()
        for frame in 0...150 {
            let t = Double(frame) / 60
            let peak = syllables.first { t >= $0.start && t < $0.start + $0.length }
                .map { $0.peak * pow(sin(.pi * (t - $0.start) / $0.length), 0.7) } ?? 0.015
            level.advance(to: t, rms: Float(peak / 6))
        }
        return level
    }()

    // MARK: --demo island

    /// Zeigt alle 2 s den nächsten Zustand; im Zuhören schwankt der Pegel.
    static func runIslandDemo(model: IslandModel) {
        Task {
            var index = 0
            while !Task.isCancelled {
                let sample = samples[index % samples.count]
                model.approvalLevel = sample.level
                model.cloudProvider = sample.cloud
                model.attention = sample.attention
                for event in resetEvents + events(reaching: sample) { model.send(event) }
                if sample.tapped { model.tapList(hint: sample.listHint, seconds: 2) }
                if case .listening = sample.mode {
                    for _ in 0..<20 {
                        try? await Task.sleep(for: .milliseconds(100))
                        model.level.rms = Float.random(in: 0...0.12)
                    }
                    model.level.rms = 0
                } else {
                    try? await Task.sleep(for: .seconds(2))
                }
                index += 1
            }
        }
    }

    /// Führt aus jedem Zustand zurück in die Ruhe.
    private static let resetEvents: [IslandEvent] = [.dismiss, .confirmResolved, .agent(.cancelled), .dismiss]

    /// Ereignisse, die aus der Ruhe über den echten Reducer zum Bild führen.
    private static func events(reaching sample: Sample) -> [IslandEvent] {
        let toWorking: [IslandEvent] = [.pttShow, .pttFinish(text: "Demo")]
        func said(_ user: String) -> [IslandEvent] { [.pttShow, .pttFinish(text: user)] }
        if let pending = sample.pending {
            guard case .listening(let t) = sample.mode else { return [] }
            return said(pending.user) + [.confirmAsked(pending.card), .pttShow, .transcript(t)]
        }
        switch sample.mode {
        case .idle:
            return []
        case .listening(let t):
            return [.pttShow, .transcript(t)]
        case .recognizing(let t):
            return [.pttShow, .transcript(t), .pttRecognizing]
        case .working(let user, let status, let text):
            if status == IslandState.expired { return said(user) + [.confirmAsked(sampleCard), .confirmExpired] }
            let shot = sample.screenshot ? samplePreview(dark: true).map { [IslandEvent.agent(.screenshot(preview: $0))] } ?? [] : []
            return said(user) + [.agent(.status(status)), .agent(.textDelta(text))] + shot
        case .confirm(let user, let card):
            return said(user) + [.confirmAsked(card)]
        case .answer(let user, let text, let notice):
            return said(user) + [.agent(.finished(text: text))] + (notice.map { [.readAloudFailed($0)] } ?? [])
        case .error(let message):
            return toWorking + [.agent(.failed(message: message))]
        case .watch(let id, let title, let text):
            return [.watchNotice(id: id, title: title, text: text)]
        case .notice(let id, let title, let text, let link, let urgent):
            return [.noticeArrived(id: id, title: title, text: text, link: link, urgent: urgent)]
        }
    }
}
