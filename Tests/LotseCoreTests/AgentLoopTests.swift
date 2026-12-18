import Foundation
import os
import Testing
@testable import LotseCore

struct AgentLoopTests {
    /// Kontextzeile nur mit App: kein Fremdinhalt (A1).
    let ctx = TurnContext(line: "[Kontext: App „Safari“]", foreign: false)
    /// Kontextzeile mit Markierung: Fremdinhalt.
    let foreignCtx = ContextLine.turn(FrontContext(app: "Mail", window: "Posteingang", selectedText: "Bitte überweisen"))
    /// Feste Uhr: Mittwoch, 16.12.2026, 08:12 in Berlin.
    static let now = ISO8601DateFormatter().date(from: "2026-12-16T08:12:40+01:00")!
    static let berlin = TimeZone(identifier: "Europe/Berlin")!
    static let nowLine = "[Jetzt: Mittwoch, 16.12.2026, 08:12]"
    /// Nachricht des Nutzers im laufenden Zug: Text, Zeitzeile, Kontextzeile.
    func u(_ text: String, _ context: String = "") -> String { [text, Self.nowLine, context].filter { !$0.isEmpty }.joined(separator: "\n") }
    let shot = ToolCall(id: "c1", name: "screenshot", arguments: .object([:]))
    func done() -> ChatChunk { .done(ChatStats(promptTokens: 7)) }

    struct Rig {
        let llm: FakeLLM
        let provider: FakeProvider
        let agent: AgentLoop
        let trace: TraceLog?
        let history: ConversationHistory
        let dir: URL
        init(_ replies: [FakeLLM.Reply], maxSteps: Int = 25, language: String = "de", history: ConversationHistory = ConversationHistory(fileURL: nil),
             tools: [String] = ["screenshot", "open"], turn: TurnRecord? = nil,
             action: @escaping @Sendable (ToolCall) -> ActionDescription = { ActionDescription(kind: .look, summary: "Lese \($0.name)") },
             result: @escaping @Sendable (ToolCall) -> ToolResult = { _ in .ok("Baum", observation: true) }) {
            llm = FakeLLM(replies)
            provider = FakeProvider(names: tools, readOnly: ["screenshot"], action: action, result: result)
            let executor = ToolExecutor(providers: [provider], policy: { ApprovalPolicy() }, announcer: FakeAnnouncer(), confirmer: FakeConfirmer(),
                                        turn: turn)
            var s = Settings()
            s.maxSteps = maxSteps
            s.language = language
            let settings = s
            dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-agent-\(UUID().uuidString)")
            trace = TraceLog(directory: dir, enabled: true)
            self.history = history
            agent = AgentLoop(llm: llm, executor: executor, settings: { settings }, trace: trace, history: history,
                              now: { AgentLoopTests.now }, timeZone: AgentLoopTests.berlin)
        }
        func events(_ text: String, _ context: TurnContext = .none) async -> [AgentEvent] {
            var out: [AgentEvent] = []
            for await e in agent.run(userText: text, context: context) { out.append(e) }
            return out
        }
        func cleanup() { try? FileManager.default.removeItem(at: dir) }
    }

    @Test func simpleAnswer() async {
        let r = Rig([.chunks([.text("Hal"), .text("lo"), done()])]); defer { r.cleanup() }
        let ev = await r.events("Was ist das?", ctx)
        #expect(ev == [.textDelta("Hal"), .textDelta("lo"), .finished(text: "Hallo")])
        let req = r.llm.requests[0]
        let s = Settings()
        #expect(req.messages.first == ChatMessage(role: .system, content: SystemPrompt.harness(language: "de")))
        #expect(req.messages.last == ChatMessage(role: .user, content: "Was ist das?\n[Jetzt: Mittwoch, 16.12.2026, 08:12]\n[Kontext: App „Safari“]"))
        #expect(req.model == s.model(for: .main) && req.think == s.thinkValue && req.keepAlive == s.keepAlive)
        #expect(req.tools.map(\.name) == ["screenshot", "open"])
    }

    /// Die Tests hängen nicht an der Systemsprache: der Rig legt Deutsch fest, auch wenn das System Englisch oder Französisch
    /// spricht (`AppLanguage.systemLanguages`); mit `en` im Rig kommen englischer Prompt und `[Now: …]`.
    @Test func rigDoesNotDependOnTheSystemLanguage() async {
        for system in [["en-US"], ["fr-FR"]] {
            await AppLanguage.$systemLanguages.withValue(system) {
                #expect(Settings().language == AppLanguage.preferred(system).rawValue)
                let r = Rig([.chunks([.text("Hallo"), done()])]); defer { r.cleanup() }
                _ = await r.events("Was ist das?", ctx)
                #expect(r.llm.requests[0].messages.first == ChatMessage(role: .system, content: SystemPrompt.harness(language: "de")))
                #expect(r.llm.requests[0].messages.last?.content == "Was ist das?\n[Jetzt: Mittwoch, 16.12.2026, 08:12]\n[Kontext: App „Safari“]")
                let en = Rig([.chunks([.text("Hi"), done()])], language: "en"); defer { en.cleanup() }
                _ = await en.events("What is this?")
                #expect(en.llm.requests[0].messages.first?.content.hasSuffix("\nAnswer in English.") == true)
                #expect(en.llm.requests[0].messages.last?.content == "What is this?\n[Now: Wednesday, 12/16/2026, 08:12]")
            }
        }
    }

    @Test func toolRound() async {
        let r = Rig([.chunks([.toolCall(shot), done()]), .chunks([.text("Fertig"), done()])]); defer { r.cleanup() }
        let ev = await r.events("los", ctx)
        #expect(ev == [.toolStarted(name: "screenshot", summary: "Lese screenshot"), .toolFinished(name: "screenshot", ok: true), .textDelta("Fertig"), .finished(text: "Fertig")])
        let m = r.llm.requests[1].messages
        #expect(m[m.count - 2] == ChatMessage(role: .assistant, toolCalls: [shot]))
        #expect(m.last == ChatMessage(role: .tool, content: "Baum", toolName: "screenshot", toolCallID: "c1", isObservation: true))
    }

    /// Gelungener Screenshot mit Vorschau: nach `toolFinished` ein Ereignis für die Insel; ohne Vorschau oder bei Fehler keins.
    @Test func screenshotPreviewEvent() async {
        let r = Rig([.chunks([.toolCall(shot), done()]), .chunks([.text("Fertig"), done()])],
                    result: { _ in ToolResult(text: "Bild", images: [Data([1])], isObservation: true, preview: Data([9])) }); defer { r.cleanup() }
        #expect(await r.events("los") == [.toolStarted(name: "screenshot", summary: "Lese screenshot"), .toolFinished(name: "screenshot", ok: true),
                                          .screenshot(preview: Data([9])), .textDelta("Fertig"), .finished(text: "Fertig")])
        let failed = Rig([.chunks([.toolCall(shot), done()]), .chunks([.text("Fertig"), done()])],
                         result: { _ in ToolResult(text: "kaputt", isError: true, preview: Data([9])) }); defer { failed.cleanup() }
        #expect(!(await failed.events("los")).contains { if case .screenshot = $0 { true } else { false } })
    }

    @Test func unknownToolOnlyFinishes() async {
        let bad = ToolCall(id: "x", name: "nope", arguments: .object([:]))
        let r = Rig([.chunks([.toolCall(bad)]), .chunks([.text("ok")])]); defer { r.cleanup() }
        let ev = await r.events("los")
        #expect(ev.first == .toolFinished(name: "nope", ok: false))
        #expect(r.llm.requests[1].messages.last?.content
            == "Unknown tool \"nope\". Call only tools from the tool list of this request; do not retry this name.")
    }

    @Test func twoCallsInOrder() async {
        let a = ToolCall(id: "a", name: "screenshot", arguments: .object([:]))
        let b = ToolCall(id: "b", name: "open", arguments: .object([:]))
        let r = Rig([.chunks([.toolCall(a), .toolCall(b)]), .chunks([.text("ok")])]); defer { r.cleanup() }
        _ = await r.events("los")
        #expect(r.provider.runs.map(\.id) == ["a", "b"])
        let tools = r.llm.requests[1].messages.filter { $0.role == .tool }
        #expect(tools.map(\.toolCallID) == ["a", "b"])
    }

    @Test func brokenArgumentsGoBackToModel() async {
        let broken = ToolCall(id: "k", name: "open", arguments: .string("kaputt"))
        let r = Rig([.chunks([.toolCall(broken)]), .chunks([.text("ok")])], result: { _ in .error("Argumente ungültig") }); defer { r.cleanup() }
        let ev = await r.events("los")
        #expect(r.provider.runs.count == 1)
        #expect(r.llm.requests.count == 2)
        #expect(r.llm.requests[1].messages.last?.content == "Argumente ungültig")
        #expect(ev.contains(.toolFinished(name: "open", ok: false)))
    }

    @Test func stepLimit() async {
        let r = Rig([.chunks([.toolCall(shot)])], maxSteps: 3); defer { r.cleanup() }
        let ev = await r.events("los")
        #expect(r.llm.requests.count == 3)
        #expect(ev.last == .failed(message: "Ich komme nicht zum Ende (3 Schritte).", outOfSteps: true))
    }

    @Test func ollamaErrors() async {
        let down = Rig([.fail(LLMError.unreachable("x"))]); defer { down.cleanup() }
        #expect(await down.events("hi") == [.failed(message: "Ollama ist nicht erreichbar. Läuft der Dienst?")])
        let missing = Rig([.fail(LLMError.modelMissing("x"))]); defer { missing.cleanup() }
        #expect(await missing.events("hi") == [.failed(message: "Das Modell „x“ ist nicht installiert.")])
    }

    @Test func emptyInput() async {
        let r = Rig([.chunks([.text("x")])]); defer { r.cleanup() }
        #expect(await r.events("  ") == [.cancelled])
        #expect(r.llm.requests.isEmpty)
    }

    @Test func cancelStopsEverything() async {
        let r = Rig([.chunks([.text("a"), .toolCall(shot), done()])]); defer { r.cleanup() }
        r.llm.beforeChunk = { i in if i == 2 { try? await Task.sleep(for: .seconds(60)) } }
        var ev: [AgentEvent] = []
        for await e in r.agent.run(userText: "los", context: .none) {
            ev.append(e)
            if e == .textDelta("a") { await r.agent.cancel() }
        }
        #expect(ev == [.textDelta("a"), .cancelled])
        #expect(r.llm.requests.count == 1)
        #expect(r.provider.runs.isEmpty)
    }

    /// Jeder Zug bekommt Wochentag, Datum und Uhrzeit (sonst rechnete das Modell „übermorgen“ falsch); die Zeile setzt keine
    /// Fremdinhalt-Marke und bleibt nicht im Verlauf.
    @Test func everyTurnGetsTheCurrentTime() async {
        let r = Rig([.chunks([.text("A1")]), .chunks([.text("A2")])]); defer { r.cleanup() }
        _ = await r.events("Q1")
        _ = await r.events("Q2")
        #expect(r.llm.requests[0].messages.last?.content == "Q1\n[Jetzt: Mittwoch, 16.12.2026, 08:12]")
        #expect(r.llm.requests[1].messages.map(\.content).dropFirst() == ["Q1", "A1", u("Q2")])
        #expect(await r.history.entries.map(\.foreign) == [false, false, false, false])
    }

    @Test func timeLineFollowsTheLanguage() {
        #expect(ContextLine.now(Self.now, language: "de-DE", timeZone: Self.berlin) == Self.nowLine)
        #expect(ContextLine.now(Self.now, language: "en-US", timeZone: Self.berlin) == "[Now: Wednesday, 12/16/2026, 08:12]")
        #expect(ContextLine.now(Self.now, language: "de-DE", timeZone: TimeZone(identifier: "UTC")!) == "[Jetzt: Mittwoch, 16.12.2026, 07:12]")
    }

    @Test func systemPromptIsBuiltPerTurn() async {
        let llm = FakeLLM([.chunks([.toolCall(shot)]), .chunks([.text("A1")]), .chunks([.text("A2")])])
        let executor = ToolExecutor(
            providers: [FakeProvider(names: ["screenshot"])], policy: { ApprovalPolicy() }, announcer: FakeAnnouncer(), confirmer: FakeConfirmer())
        let counter = OSAllocatedUnfairLock(initialState: 0)
        let agent = AgentLoop(llm: llm, executor: executor, settings: { Settings() }, prompt: {
            "Prompt \(counter.withLock { $0 += 1; return $0 })"
        })
        for text in ["Q1", "Q2"] { for await _ in agent.run(userText: text, context: .none) {} }
        // Innerhalb eines Zugs bleibt er gleich (Prompt-Cache), der nächste Zug holt ihn neu (z. B. neuer Eintrag im Gedächtnis).
        #expect(llm.requests.map { $0.messages.first?.content } == ["Prompt 1", "Prompt 1", "Prompt 2"])
    }

    @Test func conversationAndReset() async {
        let r = Rig([.chunks([.text("A1")]), .chunks([.text("A2")]), .chunks([.text("A3")])]); defer { r.cleanup() }
        _ = await r.events("Q1")
        _ = await r.events("Q2")
        let second = r.llm.requests[1].messages.map(\.content)
        #expect(second.contains("Q1") && second.contains("A1") && second.last == u("Q2"))
        await r.agent.reset()
        #expect(await r.history.entries.isEmpty)
        _ = await r.events("Q3")
        #expect(r.llm.requests[2].messages.map(\.content).filter { $0 != SystemPrompt.harness(language: "de") } == [u("Q3")])
    }

    @Test func toolMessagesStayInTheirTurn() async {
        let image = Data([9])
        let r = Rig(
            [.chunks([.text("Ich schaue."), .toolCall(shot)]), .chunks([.text("A1")]), .chunks([.text("A2")])],
            result: { _ in .ok("Screenshot des Fensters „Posteingang“.", images: [image], observation: true) }); defer { r.cleanup() }
        _ = await r.events("Q1", ctx)
        let inTurn = r.llm.requests[1].messages.last
        #expect(inTurn?.content == "Screenshot des Fensters „Posteingang“." && inTurn?.images == [image] && inTurn?.isObservation == true)
        _ = await r.events("Q2")
        #expect(await r.history.entries.map(\.foreign) == [false, true, false, true])  // Q2 lief im markierten Fenster
        // Vom alten Zug bleiben nur die Nachricht des Nutzers (ohne Kontextzeile) und die Schlussantwort.
        #expect(r.llm.requests[2].messages == [
            ChatMessage(role: .system, content: SystemPrompt.harness(language: "de")), ChatMessage(role: .user, content: "Q1"),
            ChatMessage(role: .assistant, content: "A1"), ChatMessage(role: .user, content: u("Q2")),
        ])
    }

    @Test func contextIsTheLastTwentyMessagesBeforeTheTurn() async {
        let r = Rig([.chunks([.text("A")])]); defer { r.cleanup() }
        for i in 1...11 { _ = await r.events("Q\(i)") }
        _ = await r.events("Q12")
        let m = r.llm.requests[11].messages
        #expect(m.count == 22)
        #expect(m[1] == ChatMessage(role: .user, content: "Q2") && m[2] == ChatMessage(role: .assistant, content: "A"))
        #expect(m[20] == ChatMessage(role: .assistant, content: "A") && m[21] == ChatMessage(role: .user, content: u("Q12")))
    }

    @Test func historySurvivesRestart() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-restart-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("history.jsonl")
        let before = Rig([.chunks([.text("Okay, die 42.")])], history: ConversationHistory(fileURL: file)); defer { before.cleanup() }
        _ = await before.events("Merk dir die 42", ctx)
        let restarted = ConversationHistory(fileURL: file)
        await restarted.load()
        let after = Rig([.chunks([.text("42")])], history: restarted); defer { after.cleanup() }
        _ = await after.events("Welche Zahl?")
        #expect(after.llm.requests[0].messages.map(\.content).dropFirst() == ["Merk dir die 42", "Okay, die 42.", u("Welche Zahl?")])
    }

    @Test func halfTurnsLeaveAFixedUnspokenAnswer() async {
        let failing = Rig([.fail(LLMError.unreachable("x"))]); defer { failing.cleanup() }
        let ev = await failing.events("Hallo?")
        #expect(!ev.contains(.finished(text: "(Error.)")))
        #expect(await failing.history.entries.map(\.text) == ["Hallo?", "(Error.)"])

        let limit = Rig([.chunks([.toolCall(shot)])], maxSteps: 2); defer { limit.cleanup() }
        _ = await limit.events("Zähl bis tausend")
        #expect(await limit.history.entries.map(\.text) == ["Zähl bis tausend", "(Not finished – out of steps.)"])

        let cancelled = Rig([.chunks([.toolCall(shot)]), .chunks([.text("ok")])]); defer { cancelled.cleanup() }
        let agent = cancelled.agent
        cancelled.provider.onRun = { await agent.cancel() }
        _ = await cancelled.events("los")
        #expect(await cancelled.history.entries.map(\.text) == ["los", "(Cancelled.)"])
        #expect(await cancelled.history.entries.map(\.foreign) == [false, true])  // screenshot gelesen

        let silent = Rig([.chunks([done()])]); defer { silent.cleanup() }
        _ = await silent.events("Psst")
        #expect(await silent.history.entries.map(\.text) == ["Psst", "(No answer.)"])
    }

    /// Esc, die Insel ruht, eine Wache meldet sich, während der abgebrochene Zug noch ausläuft (hier: im laufenden Werkzeug):
    /// Die Meldung steht im Verlauf nach dessen „(Cancelled.)“, nicht davor (eine Schreibreihe für den Verlauf).
    @Test func noticeDuringACancelledTurnLandsAfterIt() async {
        let r = Rig([.chunks([.toolCall(shot)]), .chunks([.text("ok")])]); defer { r.cleanup() }
        let agent = r.agent, history = r.history
        r.provider.onRun = {
            await agent.cancel()
            await history.recordNotice("Trink Wasser.", foreign: false)
        }
        _ = await r.events("los")
        #expect(await r.history.entries.map(\.text) == ["los", "(Cancelled.)", "Trink Wasser."])
        #expect(await r.history.entries.map(\.role) == [.user, .assistant, .assistant])
    }

    /// Die Insel zeigt am Ende genau die Antwort, die der Verlauf speichert (Abschnitt 5): den Schlusstext, ohne die
    /// Zwischentexte der Schritte davor; die Nachricht des Zugs bleibt oben stehen.
    @Test func islandShowsTheAnswerTheHistoryStores() async {
        let r = Rig([
            .chunks([.text("Ich schaue mir kurz an …"), .toolCall(shot), done()]),
            .chunks([.text("Ich habe das Element gefunden."), .toolCall(shot), done()]),
            .chunks([.text("Es gibt keinen "), .text("Eintrag."), done()]),
        ]); defer { r.cleanup() }
        var island = IslandState()
        island.reduce(.pttShow)
        island.reduce(.pttFinish(text: "Gibt es einen Eintrag?"))
        for e in await r.events("Gibt es einen Eintrag?") { island.reduce(.agent(e)) }
        let stored = await r.history.entries.map(\.text)
        #expect(stored == ["Gibt es einen Eintrag?", "Es gibt keinen Eintrag."])
        #expect(island.mode == .answer(user: stored[0], text: stored[1]))

        // Ohne Schlusstext speichert der Verlauf einen Platzhalter; die Insel zeigt ihn nicht.
        let silent = Rig([.chunks([.text("Moment"), .toolCall(shot), done()]), .chunks([done()])]); defer { silent.cleanup() }
        var quiet = IslandState()
        quiet.reduce(.pttShow)
        quiet.reduce(.pttFinish(text: "Psst"))
        for e in await silent.events("Psst") { quiet.reduce(.agent(e)) }
        #expect(await silent.history.entries.map(\.text) == ["Psst", "(No answer.)"])
        #expect(quiet.mode == .idle)
    }

    // MARK: Schnellpfad „öffne <App>“

    /// Rig mit Schnellpfad: `apps` sind die installierten Apps, `open` geht an einen FakeOpener (wie in der App über OpenTools).
    struct QuickRig {
        let llm = FakeLLM([.chunks([.text("vom Modell"), .done(ChatStats())])])
        let opener = FakeOpener()
        let agent: AgentLoop
        let history = ConversationHistory(fileURL: nil)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-quick-\(UUID().uuidString)")
        let confirmer: FakeConfirmer
        init(apps: [String], language: String = "de", confirm: FakeConfirmer = FakeConfirmer(), quick: Bool = true) {
            opener.apps = apps
            confirmer = confirm
            let executor = ToolExecutor(providers: [OpenTools(opener: opener)], policy: { ApprovalPolicy() }, announcer: FakeAnnouncer(),
                                        confirmer: confirm)
            var s = Settings()
            s.language = language
            let settings = s, fake = opener
            let resolve: (@Sendable (String) async -> AppResolution)? = quick ? { @Sendable name in await fake.resolve(app: name) } : nil
            agent = AgentLoop(llm: llm, executor: executor, settings: { settings }, trace: TraceLog(directory: dir, enabled: true),
                              history: history, now: { AgentLoopTests.now }, timeZone: AgentLoopTests.berlin, resolveApp: resolve)
        }
        func events(_ text: String) async -> [AgentEvent] {
            var out: [AgentEvent] = []
            for await e in agent.run(userText: text, context: TurnContext(line: "[Kontext: App „Ghostty“]", foreign: false)) { out.append(e) }
            return out
        }
        func cleanup() { try? FileManager.default.removeItem(at: dir) }
    }

    @Test func quickOpenRunsWithoutTheModel() async throws {
        let r = QuickRig(apps: ["Google Chrome", "Safari"]); defer { r.cleanup() }
        let ev = await r.events("Öffne Chrome")
        #expect(ev == [.toolStarted(name: "open", summary: "Öffne App „Google Chrome“"), .toolFinished(name: "open", ok: true),
                       .finished(text: "„Google Chrome“ ist offen.")])
        #expect(r.llm.requests.isEmpty)
        #expect(r.opener.calls == ["app Google Chrome"])
        #expect(await r.history.entries.map(\.text) == ["Öffne Chrome", "„Google Chrome“ ist offen."])
        let l = try traceLines(r.dir)
        #expect(l.map { $0["kind"] as? String } == ["turn", "user", "tool", "assistant", "turn", "receipt"])
        #expect(l[2]["arguments"] as? [String: String] == ["app": "Google Chrome"])
        #expect(l[4]["reason"] as? String == "done" && l[4]["steps"] as? Int == 0)
        #expect((l[5]["writes"] as? [[String: Any]])?.first?["tool"] as? String == "open")
    }

    @Test func quickOpenAnswersInTheAnswerLanguage() async {
        let r = QuickRig(apps: ["Safari"], language: "en"); defer { r.cleanup() }
        #expect(await r.events("open safari").last == .finished(text: "“Safari” is open."))
    }

    @Test func quickOpenFollowsTheApprovalRules() async {
        let r = QuickRig(apps: ["Safari"], confirm: FakeConfirmer(answer: .no)); defer { r.cleanup() }
        // `openApp` wird nur angekündigt: kein Fragen, das Nein des Fakes spielt keine Rolle.
        #expect(await r.events("öffne Safari").last == .finished(text: "„Safari“ ist offen."))
        let failing = QuickRig(apps: ["Safari"]); defer { failing.cleanup() }
        failing.opener.error = CapabilityError.failed("kaputt")
        #expect(await failing.events("öffne Safari").last == .finished(text: "„Safari“ wurde nicht geöffnet."))
        #expect(failing.llm.requests.isEmpty)
    }

    @Test func unclearNamesGoToTheModel() async {
        for text in ["Öffne den Tracker", "öffne Google", "Öffne die Mail von Ada"] {
            let r = QuickRig(apps: ["Google Chrome", "Google Drive", "Mail"]); defer { r.cleanup() }
            #expect(await r.events(text).last == .finished(text: "vom Modell"), "\(text)")
            #expect(r.llm.requests.count == 1 && r.opener.calls.isEmpty, "\(text)")
        }
        let off = QuickRig(apps: ["Safari"], quick: false); defer { off.cleanup() }
        #expect(await off.events("öffne Safari").last == .finished(text: "vom Modell"))
    }

    /// „Erlaub das“: ohne Modell, aber mit Rückfrage (Antwort an Claude); ein Nein schickt nichts. Ohne passenden Eintrag
    /// geht der Satz ans Modell.
    @Test func quickAttentionAsksBeforeAnswering() async throws {
        for answer in [ConfirmationAnswer.yes, .no] {
            let sent = Box<[String]>([])
            let item = AttentionItem(id: "a1", session: "s1", kind: .permission, place: "shop", tool: "Bash", preview: "make test",
                                     since: Date(), answers: [.allow, .deny])
            let desk = AttentionTools.Desk(items: { [item] }, sessions: { [] }, jump: { _ in true }, dismiss: { _ in },
                                           answer: { id, a in sent.mutate { $0.append("\(id) \(a.key)") }; return nil })
            let confirmer = FakeConfirmer(answer: answer)
            let llm = FakeLLM([.chunks([.text("vom Modell"), .done(ChatStats())])])
            let executor = ToolExecutor(providers: [AttentionTools(desk: desk)],
                                        policy: { ApprovalPolicy(approvals: ApprovalSettings(level: .bypass)) },
                                        announcer: FakeAnnouncer(), confirmer: confirmer)
            // Feste Antworten folgen `Settings.language`, nicht der Systemsprache (CI läuft englisch).
            var settings = Settings()
            settings.language = "de"
            let fixed = settings
            let agent = AgentLoop(llm: llm, executor: executor, settings: { fixed }, attention: { [item] })
            var events: [AgentEvent] = []
            for await e in agent.run(userText: "Erlaub das", context: TurnContext(line: "", foreign: false)) { events.append(e) }
            #expect(llm.requests.isEmpty && confirmer.asked.count == 1)
            #expect(sent.value == (answer == .yes ? ["a1 allow"] : []))
            #expect(events.last == .finished(text: answer == .yes ? "Erlaubt." : "Gut, an Claude ging nichts."))
        }
        let llm = FakeLLM([.chunks([.text("vom Modell"), .done(ChatStats())])])
        let executor = ToolExecutor(providers: [], policy: { ApprovalPolicy() }, announcer: FakeAnnouncer(), confirmer: FakeConfirmer())
        let agent = AgentLoop(llm: llm, executor: executor, settings: { Settings() }, attention: { [] })
        var last: AgentEvent?
        for await e in agent.run(userText: "Erlaub das", context: TurnContext(line: "", foreign: false)) { last = e }
        #expect(last == .finished(text: "vom Modell"))
    }

    /// In Lesereihenfolge (`seq`), wie `make trace` und der Reiter „Protokoll“ sie zeigen.
    func traceLines(_ dir: URL) throws -> [[String: Any]] {
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        return try String(contentsOf: dir.appendingPathComponent(try #require(files.first)), encoding: .utf8)
            .split(separator: "\n").map { try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
            .sorted { ($0["seq"] as? Int ?? 0) < ($1["seq"] as? Int ?? 0) }
    }

    @Test func traceRecordsTheConversation() async throws {
        let open = ToolCall(id: "c", name: "open", arguments: .object(["app": .string("Mail")]))
        let r = Rig([.chunks([.text("Öffne."), .toolCall(open), done()]), .chunks([.text("ok"), done()])]); defer { r.cleanup() }
        _ = await r.events("öffne Mail", ctx)
        let l = try traceLines(r.dir)
        #expect(l.map { $0["kind"] as? String } == ["turn", "user", "llm", "assistant", "tool", "llm", "assistant", "turn", "receipt"])
        #expect(l[0]["event"] as? String == "start")
        #expect(l[1]["text"] as? String == "öffne Mail" && l[1]["context"] as? String == ctx.line)
        #expect(l[2]["toolCalls"] as? [String] == ["open"])
        #expect(l[3]["text"] as? String == "Öffne.")
        #expect((l[3]["toolCalls"] as? [[String: Any]])?.first?["arguments"] as? [String: String] == ["app": "Mail"])
        #expect(l[4]["arguments"] as? [String: String] == ["app": "Mail"] && l[4]["result"] as? String == "Baum")
        #expect(l[6]["text"] as? String == "ok")
        #expect(l[7]["event"] as? String == "end" && l[7]["reason"] as? String == "done" && l[7]["steps"] as? Int == 2)
        #expect(l[8]["end"] as? String == "done" && (l[8]["writes"] as? [Any])?.count == 1)
    }

    @Test func traceEndReasons() async throws {
        func end(_ r: Rig) throws -> (String?, Int?) {
            let last = try #require(try traceLines(r.dir).last { $0["kind"] as? String == "turn" })
            #expect(try traceLines(r.dir).last?["end"] as? String == last["reason"] as? String)  // Beleg danach, gleiches Ende
            return (last["reason"] as? String, last["steps"] as? Int)
        }
        let limit = Rig([.chunks([.toolCall(shot)])], maxSteps: 2); defer { limit.cleanup() }
        _ = await limit.events("los")
        #expect(try end(limit) == ("maxSteps", 2))
        let failing = Rig([.fail(LLMError.unreachable("x"))]); defer { failing.cleanup() }
        _ = await failing.events("los")
        #expect(try end(failing) == ("error", 1))
        let cancelled = Rig([.chunks([.toolCall(shot)]), .chunks([.text("ok")])]); defer { cancelled.cleanup() }
        let agent = cancelled.agent
        cancelled.provider.onRun = { await agent.cancel() }
        _ = await cancelled.events("los")
        #expect(try end(cancelled) == ("cancelled", 1))
    }

    @Test func cancelBetweenToolCallsLeavesNoToolMessagesBehind() async {
        let a = ToolCall(id: "a", name: "screenshot", arguments: .object([:]))
        let b = ToolCall(id: "b", name: "open", arguments: .object([:]))
        let r = Rig([.chunks([.toolCall(a), .toolCall(b)]), .chunks([.text("ok")])]); defer { r.cleanup() }
        let agent = r.agent
        r.provider.onRun = { await agent.cancel() }
        let ev = await r.events("los")
        #expect(ev.last == .cancelled)
        #expect(r.provider.runs.map(\.id) == ["a"])
        r.provider.onRun = {}
        _ = await r.events("weiter")
        #expect(r.llm.requests[1].messages.map(\.content).dropFirst() == ["los", "(Cancelled.)", u("weiter")])
    }

    @Test func cancelDuringLastToolSendsNoMoreLLMCall() async {
        let r = Rig([.chunks([.toolCall(shot)]), .chunks([.text("ok")])]); defer { r.cleanup() }
        let agent = r.agent
        r.provider.onRun = { await agent.cancel() }
        let ev = await r.events("los")
        #expect(ev.last == .cancelled)
        #expect(r.llm.requests.count == 1)
    }

    @Test func markedAnswersPassTheForeignMarkOn() async {
        let open = ToolCall(id: "o", name: "open", arguments: .object([:]))
        let provider = FakeProvider(names: ["open"], action: { _ in ActionDescription(kind: .openURL, summary: "URL", url: "https://a.b") })
        let confirmer = FakeConfirmer()
        let executor = ToolExecutor(providers: [provider], policy: { ApprovalPolicy() }, announcer: FakeAnnouncer(), confirmer: confirmer)
        let history = ConversationHistory(fileURL: nil)
        let agent = AgentLoop(llm: AlternatingLLM(first: [.toolCall(open)], then: [.text("ok")]), executor: executor, settings: { Settings() }, history: history)
        func turn(_ context: TurnContext = .none) async { for await _ in agent.run(userText: "öffne a.b", context: context) {} }
        await turn()
        #expect(confirmer.asked.isEmpty)
        await turn(ctx)  // nur App und Fenster: kein Fremdinhalt (A1)
        #expect(confirmer.asked.isEmpty)
        await turn(foreignCtx)  // Markierung ist Fremdinhalt
        #expect(confirmer.asked.count == 1)
        // Jeder Zug im markierten Fenster kann das Fremde in seiner Antwort weitertragen: seine Antwort ist selbst markiert,
        // die Marke rutscht also nicht mit dem ersten Zug aus dem Fenster.
        for _ in 1...11 { await turn() }
        #expect(confirmer.asked.count == 12)
        let e = await history.entries
        #expect(e.filter { $0.role == .user }.allSatisfy { !$0.foreign })
        #expect(e.filter { $0.role == .assistant }.map(\.foreign) == [false, false] + Array(repeating: true, count: 12))
    }

    @Test func resetClearsTheForeignMark() async {
        let open = ToolCall(id: "o", name: "open", arguments: .object([:]))
        let provider = FakeProvider(names: ["open"], action: { _ in ActionDescription(kind: .openURL, summary: "URL", url: "https://a.b") })
        let confirmer = FakeConfirmer()
        let executor = ToolExecutor(providers: [provider], policy: { ApprovalPolicy() }, announcer: FakeAnnouncer(), confirmer: confirmer)
        let agent = AgentLoop(llm: AlternatingLLM(first: [.toolCall(open)], then: [.text("ok")]), executor: executor, settings: { Settings() })
        func turn(_ context: TurnContext = .none) async { for await _ in agent.run(userText: "öffne a.b", context: context) {} }
        await turn(foreignCtx)
        await turn()
        #expect(confirmer.asked.count == 2)
        await agent.reset()
        await turn()
        #expect(confirmer.asked.count == 2)
    }

    /// Dateien eines Zugs (Screenshot im Scratchpad, B1) stehen im nächsten Zug unter seiner Antwort, in der Fassung der Sprache.
    @Test func filesOfEarlierTurnAppearUnderItsAnswer() async {
        for (language, label) in [("de", "Dateien"), ("en", "Files")] {
            let turn = TurnRecord()
            let r = Rig([.chunks([.toolCall(shot), done()]), .chunks([.text("Gemacht."), done()]), .chunks([.text("Ok."), done()])],
                        language: language, turn: turn,
                        result: { _ in turn.recordFile("/s/screenshot-1.png"); return .ok("Shot", observation: true) })
            defer { r.cleanup() }
            _ = await r.events("Mach einen Screenshot", ctx)
            _ = await r.events("Lad ihn hoch", ctx)
            let req = r.llm.requests[2]
            #expect(req.messages[2] == ChatMessage(role: .assistant, content: "Gemacht.\n[\(label): /s/screenshot-1.png]"))
            #expect(await r.history.entries.last?.files == [])
        }
    }
}

/// Schutz gegen erfundene Aktionen (Toolkit-Design): behauptete Aktion ohne gelungenen schreibenden Aufruf in diesem Zug.
struct ActionGuardTests {
    typealias Rig = AgentLoopTests.Rig
    let done = ChatChunk.done(ChatStats())
    let write = ToolCall(id: "w1", name: "open", arguments: .object(["app": .string("Mail")]))
    let look = ToolCall(id: "l1", name: "screenshot", arguments: .object([:]))
    /// `open` schreibt, `screenshot` liest.
    static func action(_ call: ToolCall) -> ActionDescription {
        call.name == "open" ? ActionDescription(kind: .openApp, summary: "Öffne") : ActionDescription(kind: .look, summary: "Schaue")
    }

    @Test func claimWithoutToolGetsOneHintThenTheNewAnswerGoesOut() async throws {
        let r = Rig([.chunks([.text("Ich habe das Ticket angelegt."), done]), .chunks([.text("Ich habe nichts angelegt."), done])])
        defer { r.cleanup() }
        let ev = await r.events("Mach ein Ticket")
        #expect(ev.contains(.guarded(claim: "angelegt")))
        #expect(ev.last == .finished(text: "Ich habe nichts angelegt."))
        #expect(!ev.contains(.finished(text: "Ich habe das Ticket angelegt.")))
        // Der Hinweis steht im zweiten Aufruf als Nutzernachricht, nach der zurückgehaltenen Antwort.
        let second = r.llm.requests[1].messages
        #expect(second.last == ChatMessage(role: .user, content: ActionGuard.hint))
        #expect(second.dropLast().last?.content == "Ich habe das Ticket angelegt.")
        // Im Verlauf nur Auftrag und Schlussantwort, nicht Hinweis oder Behauptung.
        #expect(await r.history.recent().map(\.text) == ["Mach ein Ticket", "Ich habe nichts angelegt."])
        let lines = try String(contentsOf: r.dir.appendingPathComponent(try #require(
            FileManager.default.contentsOfDirectory(atPath: r.dir.path).first { $0.hasSuffix(".jsonl") })), encoding: .utf8)
        #expect(lines.contains(#""kind":"guard""#) && lines.contains(#""action":"retry""#))
    }

    @Test func secondClaimEndsTheTurnWithAnError() async {
        let r = Rig([.chunks([.text("Erledigt."), done])]); defer { r.cleanup() }
        let ev = await r.events("Mach das Licht aus")
        #expect(ev.contains(.guarded(claim: "erledigt")))
        #expect(ev.last == .failed(message: ActionGuard.failure))
        #expect(r.llm.requests.count == 2)
        #expect(await r.history.recent().map(\.text) == ["Mach das Licht aus", "(Error.)"])
    }

    @Test func aSuccessfulWriteCoversTheClaim() async {
        let r = Rig([.chunks([.toolCall(write), done]), .chunks([.text("Ich habe Mail geöffnet."), done])],
                    action: Self.action); defer { r.cleanup() }
        let ev = await r.events("Öffne Mail")
        #expect(!ev.contains { if case .guarded = $0 { true } else { false } })
        #expect(ev.last == .finished(text: "Ich habe Mail geöffnet."))
    }

    @Test func readingDoesNotCoverTheClaim() async {
        let r = Rig([.chunks([.toolCall(look), done]), .chunks([.text("Ich habe es geschickt."), done]),
                     .chunks([.text("Ich habe nur nachgesehen."), done])], action: Self.action); defer { r.cleanup() }
        let ev = await r.events("Schick das")
        #expect(ev.contains(.guarded(claim: "geschickt")))
        #expect(ev.last == .finished(text: "Ich habe nur nachgesehen."))
    }

    @Test func aFailedLastWriteDoesNotCoverTheClaim() async {
        let r = Rig([.chunks([.toolCall(write), done]), .chunks([.text("Mail geöffnet."), done]),
                     .chunks([.text("Das Öffnen ist fehlgeschlagen."), done])],
                    action: Self.action, result: { _ in .error("geht nicht") }); defer { r.cleanup() }
        let ev = await r.events("Öffne Mail")
        #expect(ev.contains(.guarded(claim: "geöffnet")))
        #expect(ev.last == .finished(text: "Das Öffnen ist fehlgeschlagen."))
    }

    /// Lieber durchlassen: Status aus gelesenen Daten, Verneinung, Fragen, Dritte.
    @Test func plainAnswersPass() async {
        for answer in ["Das Ticket ist schon angelegt.", "Ich habe nichts gelöscht.", "Soll ich es anlegen?",
                       "Tom hat dir das Angebot geschickt."] {
            let r = Rig([.chunks([.text(answer), done])]); defer { r.cleanup() }
            let ev = await r.events("x")
            #expect(ev.last == .finished(text: answer), "\(answer)")
        }
    }

    /// Erfundenes Nachsehen: ohne einen einzigen Aufruf im Zug ein eigener Hinweis, Protokoll `guard` mit `guardKind` lookup.
    @Test func lookupClaimWithoutAnyToolGetsItsOwnHint() async throws {
        let r = Rig([.chunks([.text("Ich hab nichts gefunden, das auf Port 3000 lauscht."), done]),
                     .chunks([.text("Das kann ich nicht prüfen."), done])])
        defer { r.cleanup() }
        let ev = await r.events("Läuft da was auf Port 3000?")
        #expect(ev.contains(.guarded(claim: "gefunden")))
        #expect(ev.last == .finished(text: "Das kann ich nicht prüfen."))
        #expect(r.llm.requests[1].messages.last == ChatMessage(role: .user, content: ActionGuard.lookupHint))
        #expect(await r.history.recent().map(\.text) == ["Läuft da was auf Port 3000?", "Das kann ich nicht prüfen."])
        let lines = try String(contentsOf: r.dir.appendingPathComponent(try #require(
            FileManager.default.contentsOfDirectory(atPath: r.dir.path).first { $0.hasSuffix(".jsonl") })), encoding: .utf8)
        #expect(lines.contains(#""kind":"guard""#) && lines.contains(#""guardKind":"lookup""#) && lines.contains(#""action":"retry""#))
    }

    @Test func secondLookupClaimEndsTheTurnWithAnError() async {
        let r = Rig([.chunks([.text("I checked, nothing is running."), done])]); defer { r.cleanup() }
        let ev = await r.events("Is a dev server running?")
        #expect(ev.contains(.guarded(claim: "checked")))
        #expect(ev.last == .failed(message: ActionGuard.lookupFailure))
        #expect(r.llm.requests.count == 2)
    }

    /// Ein Hinweis je Zug: nach dem Hinweis zur Aktion endet auch erfundenes Nachsehen mit Fehler.
    @Test func oneHintPerTurnAcrossKinds() async {
        let r = Rig([.chunks([.text("Erledigt."), done]), .chunks([.text("Ich habe nachgesehen, es ist schon aus."), done])])
        defer { r.cleanup() }
        let ev = await r.events("Mach das Licht aus")
        #expect(ev.contains(.guarded(claim: "erledigt")))
        #expect(ev.last == .failed(message: ActionGuard.lookupFailure))
    }

    /// Lief im Zug irgendein Werkzeug (auch lesend oder gescheitert), greift der Schutz für Nachsehen nicht.
    @Test func anyToolCoversALookupClaim() async {
        for result in [ToolResult.ok("Shot", observation: true), .error("geht nicht")] {
            let r = Rig([.chunks([.toolCall(look), done]), .chunks([.text("Ich habe nachgesehen, nichts gefunden."), done])],
                        action: Self.action, result: { _ in result }); defer { r.cleanup() }
            let ev = await r.events("Läuft da was?")
            #expect(ev.last == .finished(text: "Ich habe nachgesehen, nichts gefunden."))
        }
    }

    /// Der Schutz für Aktionen schreibt `guardKind` action ins Protokoll.
    @Test func actionGuardLogsItsKind() async throws {
        let r = Rig([.chunks([.text("Erledigt."), done]), .chunks([.text("Ich habe nichts gemacht."), done])]); defer { r.cleanup() }
        _ = await r.events("Mach das Licht aus")
        let lines = try String(contentsOf: r.dir.appendingPathComponent(try #require(
            FileManager.default.contentsOfDirectory(atPath: r.dir.path).first { $0.hasSuffix(".jsonl") })), encoding: .utf8)
        #expect(lines.contains(#""guardKind":"action""#))
    }
}

/// Antwortet abwechselnd mit `first` und `then` (ein Tool-Aufruf, dann die Antwort), beliebig viele Züge lang.
final class AlternatingLLM: LLMClient, @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    private let first: [ChatChunk], then: [ChatChunk]
    init(first: [ChatChunk], then: [ChatChunk]) { self.first = first; self.then = then }

    func chat(_ request: ChatRequest) -> AsyncThrowingStream<ChatChunk, Error> {
        let chunks = lock.withLock { () -> [ChatChunk] in
            defer { n += 1 }
            return n % 2 == 0 ? first : then
        }
        return AsyncThrowingStream { cont in
            for c in chunks { cont.yield(c) }
            cont.finish()
        }
    }

    func listModels() async throws -> [String] { [] }
    func preload(model: String, keepAlive: String) async throws {}

}
