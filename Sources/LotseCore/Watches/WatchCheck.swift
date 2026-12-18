import Foundation

/// Abschluss einer Prüfung: das Modell ruft `watch_report(found, message)`; gelesen wird nur dieser Aufruf, nie freier Text.
public struct WatchReport: Equatable, Sendable {
    public var found: Bool
    public var message: String

    public static let invalid = "watch_report needs found (boolean) and, when found is true, a short message for the user."

    public static func parse(_ args: JSONValue) -> Result<WatchReport, WatchRefusal> {
        let raw = args["found"]
        let found = raw?.boolValue ?? raw?.stringValue.flatMap { ["true": true, "false": false][$0.trimmingCharacters(in: .whitespaces).lowercased()] }
        guard let found else { return .failure(WatchRefusal(invalid)) }
        let message = WatchRequest.clean(args["message"]?.stringValue ?? "", limit: WatchRequest.textLimit)
        if found, message.isEmpty { return .failure(WatchRefusal(invalid)) }
        return .success(WatchReport(found: found, message: message))
    }
}

/// Eine Prüfung einer Wache als eingeschränkter Hintergrund-Zug: normaler Systemprompt plus `instruction`, als Nutzertext die
/// Prüfung, die Zeitzeile und (`every`) die schon gemeldeten Treffer. Angeboten werden nur lesende Werkzeuge ohne
/// `screenshot` und ohne die Wachen selbst, keins, das fragen müsste (`ToolExecutor.backgroundSpecs`), dazu `watch_report`.
/// Höchstens `maxSteps` Schritte und `timeout`; Werkzeugergebnisse bleiben Fremdinhalt. Cloud-Modelle genauso (je Schritt ein Aufruf).
public struct WatchCheckRunner: Sendable {
    public static let maxSteps = 6
    public static let timeout: Duration = .seconds(90)
    public static let reportTool = "watch_report"
    /// Nie in einer Prüfung: `screenshot` (niemand sieht zu) und die Wachen-Werkzeuge.
    public static let excluded: Set<String> = WatchTools.names.union(["screenshot"])

    public static let instruction = """
        ## Background check
        This is a background check of a watch the user set up earlier; the user is not talking to you right now. Check what \
        the user message asks with the tools you have; they only read. Then call watch_report exactly once: found true only if \
        the condition is met now, with a short message for the user in the answer language (one or two sentences that name \
        what you found); otherwise found false. Do not answer in plain text and do not ask questions.
        """
    public static let reportHint = "Finish the check: call watch_report."
    public static let notOffered = "Not available in a background check. Nothing was done. Use only the offered tools, then call watch_report."

    static var reportSpec: ToolSpec {
        ToolSpec(name: reportTool, description: "Finishes this background check. Call it exactly once.",
                 parameters: .object(["type": .string("object"), "properties": .object([
                     "found": .object(["type": .string("boolean"), "description": .string("true if the condition is met now")]),
                     "message": .object(["type": .string("string"), "description": .string(
                         "Short message for the user in the answer language; required when found is true")]),
                 ]), "required": .array([.string("found")])]))
    }

    private let llm: any LLMClient
    private let executor: ToolExecutor
    let settings: @Sendable () async -> Settings
    private let prompt: @Sendable () async -> String
    let now: @Sendable () -> Date
    let timeZone: TimeZone
    private let limit: Duration
    /// Beleg je Prüfung (`RunReceipt`); die Zeile `watch` mit Dauer und Tokens schreibt der Scheduler.
    private let trace: TraceLog?

    /// `executor`: eigener mit `background: true` über dieselben Anbieter wie der Agent; `prompt`: der normale Systemprompt.
    public init(llm: any LLMClient, executor: ToolExecutor, settings: @escaping @Sendable () async -> Settings,
                prompt: @escaping @Sendable () async -> String, now: @escaping @Sendable () -> Date = { Date() },
                timeZone: TimeZone = .current, timeout: Duration = WatchCheckRunner.timeout, trace: TraceLog? = nil) {
        self.trace = trace
        self.llm = llm; self.executor = executor; self.settings = settings; self.prompt = prompt
        self.now = now; self.timeZone = timeZone; limit = timeout
    }

    /// Nutzertext der Prüfung.
    public static func userMessage(_ w: Watch, time: String) -> String {
        var parts = [w.check ?? w.title, time]
        if w.kind == .every, !w.reported.isEmpty {
            parts.append("Already reported, do not report again:\n" + w.reported.map { "- \($0)" }.joined(separator: "\n"))
        }
        return parts.joined(separator: "\n")
    }

    public func run(_ w: Watch) async -> WatchCheckResult {
        let start = ContinuousClock.now
        let stats = Stats()
        let limit = limit
        let outcome: WatchCheckResult.Outcome = await withTaskGroup(of: WatchCheckResult.Outcome?.self) { group in
            group.addTask { await self.loop(w, stats) }
            group.addTask {
                try? await Task.sleep(for: limit)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            if Task.isCancelled { return .cancelled }
            return first ?? .failed("timeout after \(Int(limit / .seconds(1))) s")
        }
        var result = stats.result
        result.outcome = outcome
        result.ms = Int((ContinuousClock.now - start) / .milliseconds(1))
        result.foreign = await executor.tainted
        if let trace {
            let s = await settings()
            let end = switch outcome {
            case .found: "found"
            case .notFound: "notFound"
            case .failed: "failed"
            case .cancelled: "cancelled"
            }
            await trace.receipt(RunReceipt(trigger: .watch(id: w.id, title: w.title), model: s.model(for: .main), think: s.think,
                                           level: await executor.approvalLevel().rawValue, writes: await executor.receiptWrites, end: end))
        }
        return result
    }

    private func loop(_ w: Watch, _ stats: Stats) async -> WatchCheckResult.Outcome {
        let s = await settings()
        let time = ContextLine.now(now(), language: s.language, timeZone: timeZone)
        let task = Job(instruction: Self.instruction, report: Self.reportSpec, hint: Self.reportHint, notOffered: Self.notOffered,
                        invalid: WatchReport.invalid, excluded: Self.excluded)
        let outcome = await background(task, check: w.check ?? "", message: Self.userMessage(w, time: time),
                                       tainted: w.foreign || !w.reported.isEmpty, stats: stats) { args -> WatchReport? in
            if case .success(let r) = WatchReport.parse(args) { r } else { nil }
        }
        switch outcome {
        case .done(let r): return r.found ? .found(r.message) : .notFound
        case .failed(let why): return .failed(why)
        case .cancelled: return .cancelled
        }
    }

    /// Ein eingeschränkter Hintergrund-Zug mit eigenem Abschluss-Werkzeug (Wachen, Meldungen der Leitstelle).
    struct Job: Sendable {
        var instruction: String
        var report: ToolSpec
        var hint: String
        var notOffered: String
        var invalid: String
        var excluded: Set<String>
    }

    enum Outcome<R: Sendable>: Sendable { case done(R), failed(String), cancelled }

    /// Schritte bis zum Abschluss-Werkzeug: angeboten nur lesende Werkzeuge ohne `excluded`, die nicht fragen müssten, dazu der
    /// Abschluss; gelesen wird nur dessen Aufruf (`parse`), nie freier Text.
    func background<R: Sendable>(_ task: Job, check: String, message: String, tainted: Bool, stats: Stats,
                                 parse: (JSONValue) -> R?) async -> Outcome<R> {
        await executor.beginTurn(userText: check, foreignContext: false, taintedHistory: tainted)
        let s = await settings()
        let system = ChatMessage(role: .system, content: await prompt() + "\n\n" + task.instruction)
        var messages = [ChatMessage(role: .user, content: message)]
        let reportName = task.report.name
        for _ in 0..<Self.maxSteps {
            if Task.isCancelled { return .cancelled }
            let offered = await executor.backgroundSpecs(excluding: task.excluded) + [task.report]
            let names = Set(offered.map(\.name))
            let request = ChatRequest(model: s.model(for: .main), messages: [system] + messages, tools: offered,
                                      think: s.thinkValue, keepAlive: s.keepAlive)
            var text = "", calls: [ToolCall] = [], chunkStats = ChatStats(), providerData: JSONValue?
            do {
                for try await chunk in llm.chat(request) {
                    switch chunk {
                    case .text(let t): text += t
                    case .toolCall(let c): calls.append(c)
                    case .providerData(let d): providerData = d
                    case .done(let st): chunkStats = st
                    }
                }
            } catch {
                if Task.isCancelled { return .cancelled }
                return .failed(Self.describe(error))
            }
            if Task.isCancelled { return .cancelled }
            stats.add(chunkStats, tools: calls.map(\.name).filter { $0 != reportName })
            messages.append(ChatMessage(role: .assistant, content: text, toolCalls: calls, providerData: providerData))
            if let call = calls.first(where: { $0.name == reportName }), let r = parse(call.arguments) {
                return .done(r)
            }
            if calls.isEmpty {
                messages.append(ChatMessage(role: .user, content: task.hint))
                continue
            }
            for call in calls {
                if Task.isCancelled { return .cancelled }
                let result: ToolResult = if call.name == reportName {
                    .error(task.invalid)
                } else if !names.contains(call.name) {
                    .error(task.notOffered)  // nie etwas außerhalb der Auswahl, auch wenn der Executor es kennt
                } else {
                    await executor.execute(call)
                }
                messages.append(ChatMessage(role: .tool, content: result.text, images: result.images, toolName: call.name,
                                            toolCallID: call.id, isObservation: result.isObservation))
            }
        }
        return .failed("no \(reportName) after \(Self.maxSteps) steps")
    }

    /// Fürs Protokoll; ohne Texte von Servern (die könnten Geheimnisse nennen).
    static func describe(_ error: Error) -> String {
        switch error as? LLMError {
        case .unreachable: "model unreachable"
        case .modelMissing(let m): "model missing: \(m)"
        case .http(let code, _): "HTTP \(code)"
        case .cloud(let provider, let failure): "\(provider.rawValue): \(String(describing: failure).prefix(80))"
        case nil: "model stream failed"
        }
    }

    /// Messwerte über alle Schritte, auch wenn das Zeitlimit greift.
    final class Stats: @unchecked Sendable {
        private let lock = NSLock()
        private var value = WatchCheckResult(outcome: .notFound)
        func add(_ s: ChatStats, tools: [String]) {
            lock.withLock {
                value.steps += 1
                value.promptTokens += s.promptTokens
                value.outputTokens += s.outputTokens
                value.tools += tools
            }
        }
        var result: WatchCheckResult { lock.withLock { value } }
    }
}

/// Hintergrund: niemand sieht eine Ankündigung (der Executor mit `background: true` ruft sie ohnehin nicht).
public struct NoAnnouncement: ActionAnnouncing {
    public init() {}
    public func announce(_ action: ActionDescription) async throws {}
}

/// Hintergrund: niemand kann antworten (der Executor mit `background: true` fragt ohnehin nicht).
public struct NoConfirmation: Confirming {
    public init() {}
    public func confirm(_ action: ActionDescription, reason: String) async -> ConfirmationAnswer { .no }
}
