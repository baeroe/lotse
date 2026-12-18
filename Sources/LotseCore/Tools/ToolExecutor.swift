import Foundation

public protocol ActionAnnouncing: Sendable {
    /// Wirft `CancellationError`, wenn der Nutzer abbricht.
    func announce(_ action: ActionDescription) async throws
}

public protocol Confirming: Sendable {
    func confirm(_ action: ActionDescription, reason: String) async -> ConfirmationAnswer
}

/// Die eine Tür für jeden Tool-Aufruf, mit Freigabe-Prüfung (Design 4, 5.7).
public actor ToolExecutor {
    private let providers: [any ToolProvider]
    private let policy: @Sendable () async -> ApprovalPolicy
    private let announcer: any ActionAnnouncing
    private let confirmer: any Confirming
    private let onAlwaysAllow: @Sendable (ToolCall) async -> Void
    private let trace: TraceLog?
    /// Bild des Zugs für `save_screenshot`; je Zug geleert.
    private let turn: TurnRecord?
    private var owners: [String: any ToolProvider] = [:]
    /// Dieser Zug hat Fremdinhalt gelesen (Markierung oder Adresse der Kontextzeile, Bildschirm, MCP, Skript-Tools,
    /// Skills aus Paketen, markierter Verlauf; Freiheit-Design A1).
    private var turnForeign = false
    /// Im Kontextfenster liegt ein Zug, der Fremdinhalt gelesen hat.
    private var historyForeign = false
    private var foreignContentRead: Bool { turnForeign || historyForeign }
    private var spokenText = ""
    /// Frühere Nutzertexte aus dem Kontextfenster, für den Prüfer.
    private var earlierUserTexts: [String] = []
    /// Prüfer in „Auto“ (Freiheit-Design A3); ohne fragt Lotse, wo er entscheiden würde.
    private let judge: (any ActionJudging)?
    /// Sperrliste für Pfad-Argumente von MCP und Skript-Tools (Freiheit-Design A4), in jedem Modus.
    private let secretPaths: SecretPaths?
    /// Beschreibungen aus dem letzten `specs()`, für den Prüfer.
    private var descriptions: [String: String] = [:]
    private var writes = WriteState()
    /// Möglicherweise schreibende Aufrufe dieses Zugs für den Beleg im Protokoll (`RunReceipt`).
    private var receipt: [RunReceipt.Write] = []
    /// Werkzeuge mit `ToolSpec.readOnly` aus dem letzten `specs()`.
    private var readOnlyNames: Set<String> = []
    /// Hintergrund-Prüfung einer Wache: niemand kann antworten. Was fragen müsste, wird abgelehnt statt gefragt, Ankündigungen
    /// entfallen (nur lesende Werkzeuge werden angeboten, `backgroundSpecs`).
    private let background: Bool
    /// Kennung je Rahmen um fremden Text (A2); im Test fest.
    private let frameID: @Sendable () -> String

    public init(
        providers: [any ToolProvider], policy: @escaping @Sendable () async -> ApprovalPolicy,
        announcer: any ActionAnnouncing, confirmer: any Confirming,
        onAlwaysAllow: @escaping @Sendable (ToolCall) async -> Void = { _ in }, trace: TraceLog? = nil, turn: TurnRecord? = nil,
        background: Bool = false, frameID: @escaping @Sendable () -> String = ForeignFrame.newID,
        secretPaths: SecretPaths? = .standard(), judge: (any ActionJudging)? = nil
    ) {
        self.judge = judge
        self.secretPaths = secretPaths
        self.frameID = frameID
        self.background = background
        self.trace = trace
        self.turn = turn
        self.providers = providers
        self.policy = policy
        self.announcer = announcer
        self.confirmer = confirmer
        self.onAlwaysAllow = onAlwaysAllow
    }

    /// Bei gleichem Namen gewinnt der erste Anbieter. Anbieter, die ausweichen (`yieldsNames`: MCP, Skript-Tools), kommen
    /// danach, von hinten nach vorn: der letzte weicht nur den festen aus, jeder davor zusätzlich den späteren (Skript-Tools
    /// vor MCP in der Liste weichen also auch MCP aus). Ihre Werkzeuge stehen trotzdem an ihrer Stelle in der Liste.
    public func specs() async -> [ToolSpec] {
        var lists: [[ToolSpec]] = Array(repeating: [], count: providers.count)
        var taken = Set<String>()
        for (i, p) in providers.enumerated() where !p.yieldsNames {
            lists[i] = await p.specs()
            taken.formUnion(lists[i].map(\.name))
        }
        for (i, p) in providers.enumerated().reversed() where p.yieldsNames {
            lists[i] = await p.specs(avoiding: taken)
            taken.formUnion(lists[i].map(\.name))
        }
        var result: [ToolSpec] = []
        var map: [String: any ToolProvider] = [:]
        for (i, p) in providers.enumerated() {
            for s in lists[i] where map[s.name] == nil {
                map[s.name] = p
                result.append(s)
            }
        }
        owners = map  // erst am Ende, sonst sieht ein paralleler Aufruf eine halbleere Tabelle
        readOnlyNames = Set(result.filter(\.readOnly).map(\.name))
        descriptions = Dictionary(result.map { ($0.name, $0.description) }, uniquingKeysWith: { a, _ in a })
        return result
    }

    /// Zu Beginn jedes Zugs. Markierung und Adresse im Kontext sind Fremdinhalt (`foreignContext`); über den Zug hinaus
    /// trägt die Marke der Verlauf (`taintedHistory`: ein Zug im Kontextfenster hat Fremdes gelesen, Abschnitt 4).
    /// `earlier`: frühere Nutzertexte im Kontextfenster (nie markiert), für den Prüfer.
    public func beginTurn(userText: String = "", earlier: [String] = [], foreignContext: Bool = false, taintedHistory: Bool = false) {
        spokenText = userText
        earlierUserTexts = Array(earlier.suffix(3))
        writes = WriteState()
        receipt = []
        turn?.reset()
        turnForeign = foreignContext
        historyForeign = taintedHistory
    }

    /// Der laufende Zug ist markiert: selbst Fremdes gelesen oder ein markierter Zug im Kontextfenster. Seine Antwort kann das
    /// Fremde weitertragen, der Verlauf speichert sie deshalb markiert.
    public var tainted: Bool { foreignContentRead }

    /// Was dieser Zug an möglicherweise schreibenden Aufrufen hatte (für den Schutz gegen erfundene Aktionen).
    public var writeState: WriteState { writes }

    /// Dateien, die Lotse in diesem Zug angelegt hat (Screenshots im Scratchpad), für den Verlauf.
    public var turnFiles: [String] { turn?.files ?? [] }

    /// Schreibende Aufrufe des Zugs: wie freigegeben, ob gelungen, Beleg aus dem Ergebnis.
    public var receiptWrites: [RunReceipt.Write] { receipt }

    /// Rückfrage-Stufe, die gerade gilt (für den Beleg).
    public func approvalLevel() async -> ApprovalLevel { await policy().level }

    public func resetConversation() {
        writes = WriteState()
        receipt = []
        turn?.reset()
        turnForeign = false
        historyForeign = false
    }

    public func execute(
        _ call: ToolCall, onStart: @Sendable (ActionDescription) async -> Void = { _ in }
    ) async -> ToolResult {
        if owners.isEmpty { _ = await specs() }
        guard let provider = owners[call.name] else { return .error(ToolError.unknownTool(call.name, offered: owners.keys.sorted())) }
        var action = await provider.describe(call)
        if action.tool == nil { action.tool = call.name }
        // Vor jeder Freigabe, ohne Rückfrage und ohne Prüfer: MCP-Server und Skripte können Dateien lesen und senden.
        if action.kind == .mcp || action.kind == .script, let hit = secretPaths?.firstProtected(in: call.arguments) {
            receipt.append(.init(tool: call.name, authorization: .blocked, ok: false))
            return .error(ToolError.protectedPath(hit))
        }
        await onStart(action)
        if action.kind == .invalid {
            if isWrite(call.name) { receipt.append(.init(tool: call.name, authorization: .invalid, ok: false)) }
            return .error(action.summary)
        }
        var (result, authorization, verdict) = await authorizeAndRun(call, provider: provider, action: action)
        // Unbekannte und ungültige Aufrufe zählen nicht: lesend oder schreibend ist dort nicht bekannt (lieber durchlassen).
        // Die Shell stuft je Aufruf ein (`ActionDescription.readOnly`), sonst gilt `ToolSpec.readOnly`.
        if action.readOnly.map({ !$0 }) ?? isWrite(call.name) {
            writes.record(ok: !result.isError)
            receipt.append(.init(tool: call.name, authorization: authorization, ok: !result.isError,
                                 evidence: result.isError ? nil : RunReceipt.evidence(in: result.text), judge: verdict?.decision.rawValue))
        }
        // Erst nach dem Beleg: der liest das Ergebnis ohne Rahmen. Lotses Hinweis steht hinter dem Rahmen.
        if result.foreignText, !result.text.isEmpty {
            result.text = ForeignFrame.wrap(result.text, source: Self.frameSource(call, action), id: frameID())
        }
        if let note = result.note {
            result.text = result.text.isEmpty ? note : result.text + "\n" + note
            result.note = nil
        }
        return result
    }

    /// Quelle im Rahmen: `mcp:<werkzeug>`, `tool:<werkzeug>` (Skript-Tool), `skill:<name>`, sonst der Werkzeugname.
    static func frameSource(_ call: ToolCall, _ action: ActionDescription) -> String {
        switch action.kind {
        case .mcp: "mcp:" + call.name
        case .script: "tool:" + call.name
        case .shell: "shell"
        case .skill: "skill:" + (call.arguments["name"]?.stringValue ?? "")
        default: call.name
        }
    }

    /// Kann das Werkzeug etwas ändern? Alles aus dem letzten `specs()` ohne `ToolSpec.readOnly`; Unbekanntes nicht.
    public func isWrite(_ name: String) -> Bool { owners[name] != nil && !readOnlyNames.contains(name) }

    /// Werkzeuge für eine Hintergrund-Prüfung: nur lesende ohne `excluding` (`screenshot`, die Wachen-Werkzeuge) und keins, das
    /// beim jetzigen Stand fragen oder den Prüfer bräuchte (Modus, Fremdinhalt des Zugs; z. B. in „Auto“ alles nach draußen
    /// nach Fremdinhalt). Je Schritt neu, denn nach dem ersten Fremdinhalt fällt mehr weg.
    public func backgroundSpecs(excluding: Set<String>) async -> [ToolSpec] {
        let all = await specs()
        let rules = await policy()
        var out: [ToolSpec] = []
        for spec in all where spec.readOnly && !excluding.contains(spec.name) {
            guard let provider = owners[spec.name] else { continue }
            switch rules.risk(for: await provider.probe(spec.name), tainted: foreignContentRead, readOnly: true) {
            case .confirm, .judge: continue  // bräuchte den Nutzer oder den Prüfer (der nur Nutzertexte prüft)
            case .free, .announce: break
            }
            out.append(spec)
        }
        return out
    }

    /// Alle Werkzeuge aus dem letzten `specs()`, die etwas ändern können.
    public var writeNames: Set<String> { Set(owners.keys).subtracting(readOnlyNames) }

    private func authorizeAndRun(
        _ call: ToolCall, provider: any ToolProvider, action: ActionDescription
    ) async -> (ToolResult, RunReceipt.Authorization, JudgeVerdict?) {
        var grant = false
        let rules = await policy()
        let readOnly = action.readOnly ?? readOnlyNames.contains(call.name)
        let risk = rules.risk(for: action, tainted: foreignContentRead, spoken: spokenText, readOnly: readOnly)
        let level = rules.level.rawValue
        var authorization: RunReceipt.Authorization
        var verdict: JudgeVerdict?
        switch risk {
        case .free:
            authorization = action.kind == .mcp && action.mcpAutoApproved ? .autoApproved : .free
        case .announce where background:
            authorization = .announced
        case .confirm where background, .judge where background:
            return (.error(Self.needsUser), .refused, nil)
        case .announce:
            let ok = await announce(action)
            await trace?.approval(summary: action.summary, answer: ok ? "ok" : "cancelled", level: level)
            guard ok else { return (.error("Cancelled."), .cancelled, nil) }
            // In „Bypass“: hätte „Auto“ gefragt oder den Prüfer gebraucht? Dann steht das im Beleg.
            let wouldAsk = switch rules.onAuto.risk(for: action, tainted: foreignContentRead, spoken: spokenText, readOnly: readOnly) {
            case .confirm, .judge: true
            case .free, .announce: false
            }
            authorization = rules.level == .bypass && wouldAsk ? .bypass : .announced
        case .judge:
            guard let v = await judgeAction(call, action) else {
                // Ohne Prüfer (Tests, Hintergrund ausgenommen) entscheidet der Nutzer.
                switch await askUser(action, reason: ApprovalPolicy.reason(for: action, spoken: spokenText), level: level) {
                case .failure(let r): return (r.result, r.authorization, nil)
                case .success(let (a, g)): authorization = a; grant = g
                }
                break
            }
            verdict = v
            guard !Task.isCancelled else { return (.error("Cancelled."), .cancelled, v) }  // Esc während der Prüfung
            if v.decision == .allow {
                let ok = await announce(action)
                await trace?.approval(summary: action.summary, answer: ok ? "ok" : "cancelled", level: level)
                guard ok else { return (.error("Cancelled."), .cancelled, v) }
                authorization = .judged
            } else {
                let reason = v.reason.isEmpty ? L("Prüfer unsicher") : L("Prüfer: %@", v.reason)
                switch await askUser(action, reason: reason, level: level) {
                case .failure(let r): return (r.result, r.authorization, v)
                case .success(let (a, g)): authorization = a; grant = g
                }
            }
        case .confirm(let reason):
            switch await askUser(action, reason: reason, level: level) {
            case .failure(let r): return (r.result, r.authorization, nil)
            case .success(let (a, g)): authorization = a; grant = g
            }
        }

        // Esc während Ankündigung oder Rückfrage bricht den Zug ab.
        guard !Task.isCancelled else { return (.error("Cancelled."), .cancelled, verdict) }
        var result = await provider.run(call)
        if action.kind == .mcp { result.foreignText = true }  // was ein MCP-Server liefert, ist immer fremd (Rahmen in `execute`)
        if grant { await onAlwaysAllow(call) }
        // MCP immer; sonst entscheidet das Ergebnis (Screenshot, Skript-Tool, Skill aus Paket, markierter Verlauf), nicht die Art.
        if action.kind == .mcp || result.isObservation { turnForeign = true }
        return (result, authorization, verdict)
    }

    private struct Refusal: Error { var result: ToolResult; var authorization: RunReceipt.Authorization }

    /// Rückfrage samt Ankündigung danach; Erfolg: Freigabe und ob „Ja, immer“ gilt.
    private func askUser(_ action: ActionDescription, reason: String, level: String)
        async -> Result<(RunReceipt.Authorization, Bool), Refusal> {
        let seq = TraceLog.nextSeq()  // die Antwort des Nutzers wird früher geschrieben, steht beim Lesen aber danach
        let answer = await confirmer.confirm(action, reason: reason)
        if case .other(let said) = answer {
            await trace?.approval(summary: action.summary, reason: reason, answer: "other", said: said, seq: seq, level: level)
        } else {
            await trace?.approval(summary: action.summary, reason: reason, answer: "\(answer)", seq: seq, level: level)  // yes, yesAlways, no, expired
        }
        let authorization: RunReceipt.Authorization, grant: Bool
        switch answer {
        // Ausdrücklich der Nutzer: ein nacktes „Abgelehnt.“ lasen Modelle als fehlendes Recht oder eigene Entscheidung.
        case .no: return .failure(Refusal(result: .error(Self.declined + " " + Self.declinedNext), authorization: .declined))
        case .other(let said):
            return .failure(Refusal(result: .error("\(Self.declined) The user says: \(said) Act on that instead of repeating the same call."),
                                    authorization: .declined))
        case .expired: return .failure(Refusal(result: .error(Self.expired), authorization: .expired))
        case .yes: authorization = .yes; grant = false
        case .yesAlways: authorization = .yesAlways; grant = true
        }
        guard await announce(action) else { return .failure(Refusal(result: .error("Cancelled."), authorization: .cancelled)) }
        return .success((authorization, grant))
    }

    /// Fragt den Prüfer (nil ohne Prüfer) und schreibt die Zeile `judge` ins Protokoll.
    private func judgeAction(_ call: ToolCall, _ action: ActionDescription) async -> JudgeVerdict? {
        guard let judge else { return nil }
        let request = JudgeRequest(user: spokenText, earlier: earlierUserTexts, tool: call.name,
                                   toolDescription: descriptions[call.name] ?? "", summary: action.summary, arguments: call.arguments)
        let v = await judge.judge(request)
        await trace?.judge(tool: call.name, verdict: v)
        return v
    }

    /// Anfang jeder Ablehnung (der Prüfstand erkennt sie daran).
    public static let declined = "Declined by the user. Nothing was done."
    static let declinedNext = "Do not retry the same call or offer it again."
    /// Die Rückfrage lief ohne Antwort ab (nicht abgelehnt).
    public static let expired = "The user did not answer the confirmation in time. Nothing was done. Do not retry now; tell the user it was not done."
    public static let needsUser = "Not available in a background check: this needs the user's confirmation. Nothing was done. Do not retry it; use another offered tool or report what you have."

    private func announce(_ action: ActionDescription) async -> Bool {
        do { try await announcer.announce(action); return true } catch { return false }
    }
}

/// Möglicherweise schreibende Aufrufe eines Zugs (`ToolExecutor.isWrite`; Toolkit-Design, Entscheidung 1).
public struct WriteState: Equatable, Sendable {
    /// Mindestens einer lief ohne Fehler.
    public private(set) var anySucceeded = false
    /// Der letzte wurde abgelehnt, abgebrochen oder schlug fehl.
    public private(set) var lastFailed = false

    public init(anySucceeded: Bool = false, lastFailed: Bool = false) {
        self.anySucceeded = anySucceeded
        self.lastFailed = lastFailed
    }

    mutating func record(ok: Bool) {
        if ok { anySucceeded = true }
        lastFailed = !ok
    }

    /// Eine behauptete Aktion ist hier nicht gedeckt: kein schreibender Aufruf gelang, oder der letzte scheiterte.
    public var claimUncovered: Bool { !anySucceeded || lastFailed }
}
