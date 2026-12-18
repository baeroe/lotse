import Foundation

public protocol AgentCore: Sendable {
    func run(userText: String, context: TurnContext) -> AsyncStream<AgentEvent>
    func cancel() async
    func reset() async
}

/// Die Schleife aus Design 5.4. Über Züge hinweg bleibt nur der durchgehende Verlauf (Nutzer und Schlussantworten,
/// Gedächtnis/Verlauf-Design Abschnitt 4); Tool-Aufrufe, Ergebnisse und Zwischentexte gelten nur in ihrem Zug.
public actor AgentLoop: AgentCore {
    private let llm: any LLMClient
    private let executor: ToolExecutor
    private let settings: @Sendable () async -> Settings
    private let trace: TraceLog?
    private let history: ConversationHistory
    /// Systemprompt mit eigenen Anweisungen und Gedächtnis; je Zug einmal gebaut (im Zug gleich, für den Prompt-Cache).
    /// Ohne: der Harness-Teil zur Sprache aus `settings` (Tests).
    private let prompt: (@Sendable () async -> String)?
    /// Uhr und Zeitzone für die Zeile „[Jetzt: …]“ jedes Zugs; der Prüfstand setzt eine feste Zeit.
    private let now: @Sendable () -> Date
    private let timeZone: TimeZone
    /// Fassung der Zeitzeile, wenn der Prompt eine erzwingt (Prüfstand `--prompt`); sonst die zur Sprache.
    private let variant: SystemPrompt.Variant?
    /// Aktive Wachen für die Zeile „[Wachen: …]“ jedes Zugs (`ContextLine.watches`); ohne (Tests) keine.
    private let watches: WatchScheduler?
    /// Auslöser eines Zugs für den Beleg im Protokoll; Standard: die Sprechtaste aus den Einstellungen.
    private let trigger: @Sendable (Settings) -> RunReceipt.Trigger
    /// Schnellpfad „öffne <App>“ (`QuickCommand`): löst den Namen wie `open` auf; nil = aus (alles geht ans Modell).
    private let resolveApp: (@Sendable (String) async -> AppResolution)?
    /// Schnellpfad der Leitstelle („Erlaub das“ …): die Einträge von „Das musst du tun“; nil = aus.
    private let attention: (@Sendable () async -> [AttentionItem])?
    /// Meldet den Aufruf eines Leitstellen-Befehls vor dem Ausführen (Prüfstand: zählt ihn wie einen Aufruf des Modells).
    private let onQuickCall: (@Sendable (ToolCall) async -> Void)?
    private let current = TaskBox()

    public init(
        llm: any LLMClient, executor: ToolExecutor, settings: @escaping @Sendable () async -> Settings,
        trace: TraceLog? = nil, history: ConversationHistory = ConversationHistory(fileURL: nil),
        prompt: (@Sendable () async -> String)? = nil,
        now: @escaping @Sendable () -> Date = { Date() }, timeZone: TimeZone = .current, variant: SystemPrompt.Variant? = nil,
        watches: WatchScheduler? = nil,
        trigger: @escaping @Sendable (Settings) -> RunReceipt.Trigger = { .talk(key: $0.pushToTalkKey.label(keyName: nil)) },
        resolveApp: (@Sendable (String) async -> AppResolution)? = nil,
        attention: (@Sendable () async -> [AttentionItem])? = nil,
        onQuickCall: (@Sendable (ToolCall) async -> Void)? = nil
    ) {
        self.attention = attention
        self.onQuickCall = onQuickCall
        self.trigger = trigger
        self.resolveApp = resolveApp
        self.variant = variant
        self.watches = watches
        self.now = now
        self.timeZone = timeZone
        self.llm = llm
        self.executor = executor
        self.settings = settings
        self.trace = trace
        self.history = history
        self.prompt = prompt
    }

    public nonisolated func run(userText: String, context: TurnContext) -> AsyncStream<AgentEvent> {
        AsyncStream { cont in
            let task = current.replace { previous in
                Task {
                    await previous?.value  // ein Zug nach dem anderen, der Verlauf gehört immer nur einem
                    await self.turn(userText: userText, context: context, cont)
                    cont.finish()
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    public func cancel() async { current.cancel() }

    /// „Verlauf löschen“: bricht den laufenden Zug ab und leert den Verlauf samt Datei.
    public func reset() async {
        current.cancel()
        await current.latest?.value
        await history.clear()
        await executor.resetConversation()
    }

    private enum TurnEnd: String { case done, maxSteps, cancelled, error }

    private func turn(userText: String, context: TurnContext, _ out: AsyncStream<AgentEvent>.Continuation) async {
        let text = userText.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty || Task.isCancelled { out.yield(.cancelled); return }
        // Platz im Verlauf jetzt: was während des Zugs kommt (Meldung einer Wache, auch nach Esc, solange er ausläuft), steht danach.
        let slot = await history.beginTurn()
        await trace?.turnStarted()
        await trace?.user(text: text, context: context.line)
        var steps = 0
        var answer = ""
        let s = await settings()
        let end = await runSteps(text: text, context: context, settings: s, out, count: &steps, finalAnswer: &answer)
        await trace?.turnEnded(reason: end.rawValue, steps: steps)
        if let trace {
            await trace.receipt(RunReceipt(trigger: trigger(s), model: s.model(for: .main), think: s.think,
                                           level: await executor.approvalLevel().rawValue, writes: await executor.receiptWrites,
                                           end: end.rawValue))
        }
        // Ohne Kontextzeile: die ist Fremdinhalt und gehört nur zu ihrem Zug. Ein halber Zug bekommt eine feste, nicht
        // gesprochene Antwort, damit das Modell im nächsten Zug sieht, dass er zu Ende ist (und die Marke ihren Platz hat).
        let stored = switch end {
        case .done: answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(No answer.)" : answer
        case .cancelled: "(Cancelled.)"
        case .error: "(Error.)"
        case .maxSteps: "(Not finished – out of steps.)"
        }
        await history.recordTurn(slot, user: text, answer: stored, foreign: await executor.tainted, files: await executor.turnFiles)
    }

    private func runSteps(
        text: String, context: TurnContext, settings s: Settings, _ out: AsyncStream<AgentEvent>.Continuation, count: inout Int,
        finalAnswer: inout String
    ) async -> TurnEnd {
        let window = await history.recent()
        // Fremd ist die Kontextzeile nur mit Markierung oder Webadresse (`ContextLine.turn`, Freiheit-Design A1).
        await executor.beginTurn(userText: text, earlier: window.filter { $0.role == .user }.map(\.text),
                                 foreignContext: context.foreign, taintedHistory: window.contains { $0.foreign })
        switch QuickCommand.parse(text) {
        case .openApp(let spoken)?:
            if let resolveApp, case .found(let app) = await resolveApp(spoken) {
                return await quickOpen(app, settings: s, out, finalAnswer: &finalAnswer)
            }
        case .attention(let command)?:
            if let attention, let call = QuickCommand.call(command, items: await attention()) {
                return await quickAttention(command, call, settings: s, out, finalAnswer: &finalAnswer)
            }
        case nil:
            break
        }
        let lineVariant = variant ?? .forLanguage(s.language)
        var messages = window.map { e in
            ChatMessage(role: e.role == .user ? .user : .assistant,
                        content: [e.text, ContextLine.files(e.files, variant: lineVariant)].filter { !$0.isEmpty }.joined(separator: "\n"))
        }
        // Nur der Nutzertext geht in den Verlauf; Zeit und Kontextzeile gelten nur für diesen Zug. Die Marke setzt nur die
        // Kontextzeile (wenn sie Fremdes trägt), die Zeit kommt von Lotse.
        let time = ContextLine.now(now(), language: s.language, timeZone: timeZone, variant: variant)
        let watchLine = await watches?.contextLine(variant: lineVariant) ?? ""
        messages.append(ChatMessage(role: .user, content: [text, time, watchLine, context.line].filter { !$0.isEmpty }.joined(separator: "\n")))
        let specs = await executor.specs()
        let system = ChatMessage(role: .system, content: await prompt?() ?? SystemPrompt.harness(variant, language: s.language))
        let model = s.model(for: .main)
        let steps = max(1, s.maxSteps)
        var guarded = false
        var usedTools = false

        for _ in 0..<steps {
            count += 1
            let request = ChatRequest(
                model: model, messages: [system] + messages,
                tools: specs, think: s.thinkValue, keepAlive: s.keepAlive)
            var answer = ""
            var calls: [ToolCall] = []
            var stats = ChatStats()
            var providerData: JSONValue?
            do {
                for try await chunk in llm.chat(request) {
                    switch chunk {
                    case .text(let t): answer += t; out.yield(.textDelta(t))
                    case .toolCall(let c): calls.append(c)
                    case .providerData(let d): providerData = d
                    case .done(let st): stats = st
                    }
                }
            } catch {
                if Task.isCancelled { out.yield(.cancelled); return .cancelled }
                out.yield(.failed(message: Self.message(for: error)))
                return .error
            }
            if Task.isCancelled { out.yield(.cancelled); return .cancelled }
            await trace?.llm(model: model, stats: stats, toolCalls: calls.map(\.name))
            await trace?.assistant(text: answer, toolCalls: calls)
            messages.append(ChatMessage(role: .assistant, content: answer, toolCalls: calls, providerData: providerData))
            if calls.isEmpty {
                // Schutz gegen erfundene Aktionen und erfundenes Nachsehen: die Antwort geht nicht raus; einmal je Zug bekommt
                // das Modell einen Hinweis (nicht im Verlauf), beim zweiten Mal endet der Zug mit Fehler.
                if let (claim, kind) = await claim(in: answer, language: s.language, usedTools: usedTools) {
                    await trace?.actionGuard(claim: claim, kind: kind.rawValue, retry: !guarded)
                    if guarded {
                        out.yield(.failed(message: kind.failure))
                        return .error
                    }
                    guarded = true
                    out.yield(.guarded(claim: claim))
                    messages.append(ChatMessage(role: .user, content: kind.hint))
                    continue
                }
                finalAnswer = answer
                out.yield(.finished(text: answer))
                return .done
            }

            usedTools = true
            for call in calls {
                if Task.isCancelled {
                    // Die Nachrichten des Zugs verfallen mit ihm; offene Aufrufe brauchen keine Antwort mehr.
                    out.yield(.cancelled)
                    return .cancelled
                }
                let start = ContinuousClock.now
                let result = await executor.execute(call) { action in
                    out.yield(.toolStarted(name: call.name, summary: action.summary))
                }
                let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
                await trace?.tool(call, result: result, ms: ms)
                out.yield(.toolFinished(name: call.name, ok: !result.isError))
                if !result.isError, let preview = result.preview { out.yield(.screenshot(preview: preview)) }
                messages.append(
                    ChatMessage(
                        role: .tool, content: result.text, images: result.images, toolName: call.name,
                        toolCallID: call.id, isObservation: result.isObservation))
            }
            if Task.isCancelled { out.yield(.cancelled); return .cancelled }
        }
        out.yield(.failed(message: L("Ich komme nicht zum Ende (%lld Schritte).", steps), outOfSteps: true))
        return .maxSteps
    }

    /// Was die Schlussantwort behauptet, ohne dass es im Zug geschah: eine Aktion ohne gelungenen schreibenden Aufruf
    /// (`ActionClaim.find`) oder Nachsehen, obwohl kein einziges Werkzeug lief (`ActionClaim.findLookup`).
    private func claim(in answer: String, language: String, usedTools: Bool) async -> (String, ActionGuard.Kind)? {
        let languages = ActionClaim.languages(first: language)
        if await executor.writeState.claimUncovered, let claim = ActionClaim.find(in: answer, languages: languages) {
            return (claim, .action)
        }
        if !usedTools, let claim = ActionClaim.findLookup(in: answer, languages: languages) { return (claim, .lookup) }
        return nil
    }

    /// „öffne <App>“ mit eindeutig aufgelöstem Namen: `open` über den Executor wie ein Aufruf des Modells (Ankündigung bzw.
    /// Rückfrage, Fremdinhalt-Marke, Beleg, Protokoll), dann eine feste kurze Antwort in der Antwortsprache. Kein Modellaufruf.
    private func quickOpen(_ app: String, settings s: Settings, _ out: AsyncStream<AgentEvent>.Continuation,
                           finalAnswer: inout String) async -> TurnEnd {
        let call = ToolCall(id: "quick-open", name: "open", arguments: .object(["app": .string(app)]))
        let start = ContinuousClock.now
        let result = await executor.execute(call) { action in out.yield(.toolStarted(name: call.name, summary: action.summary)) }
        await trace?.tool(call, result: result, ms: Int((ContinuousClock.now - start) / .milliseconds(1)))
        out.yield(.toolFinished(name: call.name, ok: !result.isError))
        if Task.isCancelled { out.yield(.cancelled); return .cancelled }
        let shown = ForeignText.line(app, limit: 60)
        let answer = result.isError ? L10n.format("„%@“ wurde nicht geöffnet.", language: s.appLanguage, [shown])
            : L10n.format("„%@“ ist offen.", language: s.appLanguage, [shown])
        await trace?.assistant(text: answer, toolCalls: [call])
        finalAnswer = answer
        out.yield(.finished(text: answer))
        return .done
    }

    /// Leitstellen-Befehl über den Executor wie ein Aufruf des Modells: die Antwort an Claude fragt also auch hier den Nutzer
    /// (`ActionKind.agentAnswer`). Feste kurze Antwort, kein Modellaufruf.
    private func quickAttention(_ command: QuickCommand.Attention, _ call: ToolCall, settings s: Settings,
                                _ out: AsyncStream<AgentEvent>.Continuation, finalAnswer: inout String) async -> TurnEnd {
        await onQuickCall?(call)
        let start = ContinuousClock.now
        let result = await executor.execute(call) { action in out.yield(.toolStarted(name: call.name, summary: action.summary)) }
        await trace?.tool(call, result: result, ms: Int((ContinuousClock.now - start) / .milliseconds(1)))
        out.yield(.toolFinished(name: call.name, ok: !result.isError))
        if Task.isCancelled { out.yield(.cancelled); return .cancelled }
        let language = s.appLanguage
        let answer: String
        if result.isError, result.text.hasPrefix(ToolExecutor.declined) || result.text.hasPrefix(String(ToolExecutor.expired.prefix(30))) {
            answer = L10n.format("Gut, an Claude ging nichts.", language: language, [])
        } else if result.isError {
            answer = L10n.format("Das hat nicht geklappt, an Claude ging nichts.", language: language, [])
        } else {
            switch command {
            case .jump: answer = L10n.format("Claude ist vorn.", language: language, [])
            case .allow: answer = L10n.format("Erlaubt.", language: language, [])
            case .deny: answer = L10n.format("Abgelehnt.", language: language, [])
            case .dismiss: answer = L10n.format("Abgehakt.", language: language, [])
            }
        }
        await trace?.assistant(text: answer, toolCalls: [call])
        finalAnswer = answer
        out.yield(.finished(text: answer))
        return .done
    }

    static func message(for error: Error) -> String {
        switch error as? LLMError {
        case .unreachable: L("Ollama ist nicht erreichbar. Läuft der Dienst?")
        case .modelMissing(let m): L("Das Modell „%@“ ist nicht installiert.", m)
        case .http(let code, _): L("Ollama meldet einen Fehler (HTTP %lld).", code)
        case .cloud(let provider, let failure): cloudMessage(provider.displayName, failure)
        case nil: L("Die Antwort von Ollama ist abgebrochen.")
        }
    }

    /// Meldungen zu Cloud-Fehlern für die Insel; nennen nie den Schlüssel (der Text des Servers kommt nicht hinein).
    static func cloudMessage(_ name: String, _ failure: CloudFailure) -> String {
        switch failure {
        case .missingKey: L("Kein API-Schlüssel für %@. Lege ihn in den Einstellungen unter „Allgemein“ an.", name)
        case .insecure: L("%@ nur über HTTPS: Anfrage nicht gesendet.", name)
        case .unauthorized: L("%@ lehnt den API-Schlüssel ab.", name)
        case .rateLimited: L("%@: zu viele Anfragen oder Kontingent erschöpft. Versuch es gleich noch einmal.", name)
        case .quotaExceeded: L("%@: Guthaben bzw. Kontingent erschöpft. Prüfe die Abrechnung beim Anbieter.", name)
        case .overloaded: L("%@ ist gerade überlastet. Versuch es gleich noch einmal.", name)
        case .unknownModel(let m): L("%@ kennt das Modell „%@“ nicht.", name, m)
        case .refused: L("%@ hat die Anfrage abgelehnt.", name)
        case .truncated: L("Die Antwort von %@ wurde abgeschnitten.", name)
        case .unreachable: L("%@ ist nicht erreichbar. Besteht eine Internetverbindung?", name)
        case .http(let code, _): L("%@ meldet einen Fehler (HTTP %lld).", name, code)
        case .invalidResponse: L("Die Antwort von %@ ist nicht lesbar.", name)
        }
    }
}

/// Texte des Schutzes gegen erfundene Aktionen (Toolkit-Design) und erfundenes Nachsehen.
public enum ActionGuard {
    /// Was behauptet wurde; `rawValue` steht im Protokoll (`guardKind`).
    public enum Kind: String, Sendable {
        case action, lookup

        var hint: String { self == .action ? ActionGuard.hint : ActionGuard.lookupHint }
        var failure: String { self == .action ? ActionGuard.failure : ActionGuard.lookupFailure }
    }

    /// Hinweis ans Modell im laufenden Zug.
    public static let hint = "You did not perform that action in this turn. Use a tool or say that you did not do it."
    /// Hinweis bei erfundenem Nachsehen: kein Werkzeug lief in diesem Zug.
    public static let lookupHint = "You did not check or look anything up in this turn: no tool ran. Use a tool to check, or say that you cannot check it or do not know, and ask if you need something."
    /// Fehler für die Insel, wenn das Modell es nach dem Hinweis wieder behauptet.
    public static var failure: String { L("Aktion behauptet, aber nicht ausgeführt.") }
    /// Dasselbe für behauptetes Nachsehen.
    public static var lookupFailure: String { L("Nachsehen behauptet, aber kein Werkzeug benutzt.") }
    /// Status in der Insel, während das Modell neu antwortet.
    public static var checking: String { L("Prüfe die Antwort …") }
}

private final class TaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    var latest: Task<Void, Never>? { lock.withLock { task } }

    /// Bricht den laufenden Zug ab und startet den neuen (der auf den alten wartet).
    func replace(_ make: (Task<Void, Never>?) -> Task<Void, Never>) -> Task<Void, Never> {
        lock.withLock {
            task?.cancel()
            let new = make(task)
            task = new
            return new
        }
    }

    func cancel() { lock.withLock { task?.cancel() } }
}
