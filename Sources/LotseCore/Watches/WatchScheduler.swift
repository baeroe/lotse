import Foundation

/// Uhr der Wachen; Tests setzen eine eigene.
public protocol WatchClock: Sendable {
    func now() -> Date
    /// Wartet bis `date`; wirft bei Abbruch.
    func sleep(until date: Date) async throws
}

/// Wanduhr; `Task.sleep` läuft über `ContinuousClock`, zählt also auch im Ruhezustand des Macs weiter (danach fällt
/// Verpasstes weg).
public struct SystemWatchClock: WatchClock {
    public init() {}
    public func now() -> Date { Date() }
    public func sleep(until date: Date) async throws {
        try await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)))
    }
}

/// Ergebnis einer Prüfung (`WatchCheckRunner`) samt Messwerten fürs Protokoll.
public struct WatchCheckResult: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case found(String), notFound, failed(String)
        /// Abgebrochen, weil ein Nutzer-Zug begann (oder die Wache gestoppt wurde); zählt nicht als Fehlschlag.
        case cancelled
    }

    public var outcome: Outcome
    public var ms: Int
    public var steps: Int
    public var promptTokens: Int
    public var outputTokens: Int
    /// Aufgerufene Werkzeuge.
    public var tools: [String]
    /// Die Prüfung hat Fremdinhalt gelesen (Treffer im Verlauf markiert).
    public var foreign: Bool

    public init(outcome: Outcome, ms: Int = 0, steps: Int = 0, promptTokens: Int = 0, outputTokens: Int = 0, tools: [String] = [],
                foreign: Bool = false) {
        self.outcome = outcome; self.ms = ms; self.steps = steps; self.promptTokens = promptTokens
        self.outputTokens = outputTokens; self.tools = tools; self.foreign = foreign
    }
}

/// Was die App von den Wachen erfährt.
public enum WatchEvent: Equatable, Sendable {
    /// Erinnerung fällig.
    case fired(Watch)
    /// Neuer Treffer einer Prüfung; `foreign`: aus Fremdinhalt.
    case hit(Watch, message: String, foreign: Bool)
    /// Eine Prüfung ist gelaufen (auch ohne Treffer oder gescheitert).
    case checked(Watch)
    case started(Watch)
    /// `note`: kurzer Hinweis für die Insel (`WatchEndReason.note`), sonst nil.
    case ended(Watch, WatchEndReason, note: String?)
}

/// Treibt die Wachen (Toolkit-Design, Nachtrag „Wachen“): Läufe zu `start + interval·n`; Erinnerungen sofort, Prüfungen
/// nacheinander und nie während eines Nutzer-Zugs (`setBusy`; eine laufende wird dann abgebrochen und wartet wieder);
/// je Wache höchstens ein wartender Lauf, Verpasstes fällt weg. Lebt nur im Speicher (endet mit der App).
public actor WatchScheduler {
    private var book: WatchBook
    private let clock: any WatchClock
    private let trace: TraceLog?
    private var checker: (@Sendable (Watch) async -> WatchCheckResult)?
    private var onEvent: (@Sendable (WatchEvent) async -> Void)?
    private var busy = false
    private var busySeq = 0
    /// Laufende Prüfung: Wache, Nummer (ein spätes Ergebnis einer abgebrochenen zählt nicht) und Task.
    private var running: (id: String, token: Int, task: Task<Void, Never>)?
    private var token = 0
    private var timer: Task<Void, Never>?
    private var activated = false

    public init(clock: any WatchClock = SystemWatchClock(), timeZone: TimeZone = .current, trace: TraceLog? = nil) {
        self.clock = clock
        self.trace = trace
        book = WatchBook(timeZone: timeZone)
    }

    /// Prüfung und Ereignisse; die App setzt sie, sobald der Agent steht.
    public func configure(check: @escaping @Sendable (Watch) async -> WatchCheckResult, events: @escaping @Sendable (WatchEvent) async -> Void) {
        checker = check
        onEvent = events
    }

    /// Ab jetzt weckt ein Timer zum nächsten Termin (ohne: nur `tick()`, für Tests und den Prüfstand).
    public func activate() {
        activated = true
        schedule()
    }

    public var watches: [Watch] { book.watches }
    public var calendar: Calendar { book.calendar }
    public var now: Date { clock.now() }

    /// Zeile „[Wachen: …]“ für den Nutzer-Zug, leer ohne aktive Wachen.
    public func contextLine(variant: SystemPrompt.Variant) -> String {
        ContextLine.watches(book.watches, now: clock.now(), calendar: book.calendar, variant: variant)
    }

    public func start(_ request: WatchRequest, foreign: Bool) async -> Result<Watch, WatchRefusal> {
        let result = book.start(request, now: clock.now(), foreign: foreign)
        if case .success(let w) = result {
            await trace?.watch("start", w, ["interval": .number(Double(w.interval)), "end": .string(Self.iso(w.end)), "maxCount": w.maxCount.map { .number(Double($0)) } ?? .null])
            await onEvent?(.started(w))
            schedule()
        }
        return result
    }

    /// Stoppt Wachen; eine laufende Prüfung endet sofort.
    @discardableResult
    public func stop(_ ids: [String]) async -> [Watch] {
        var stopped: [Watch] = []
        for id in ids {
            guard let w = book.remove(id) else { continue }
            if running?.id == id { running?.task.cancel(); running = nil }
            stopped.append(w)
            await trace?.watch("stop", w)
            await onEvent?(.ended(w, .stopped, note: nil))
        }
        schedule()
        if !stopped.isEmpty { await tick() }  // eine wartende Prüfung einer anderen Wache kann jetzt laufen
        return stopped
    }

    public func matching(title: String) -> [Watch] { book.matching(title: title) }

    /// Nutzer-Zug läuft (Zuhören, Erkennen, Arbeiten, Rückfrage). `seq` steigt mit jedem Wechsel; ältere Meldungen zählen nicht.
    public func setBusy(_ busy: Bool, seq: Int) async {
        guard seq > busySeq else { return }
        busySeq = seq
        self.busy = busy
        if busy, let r = running {
            r.task.cancel()
            running = nil
            book.requeue(r.id, since: clock.now())
        }
        if !busy { await tick() }
    }

    /// Fälliges erledigen: Erinnerungen ansagen, eine wartende Prüfung starten, Abgelaufenes beenden, Wecker stellen.
    public func tick() async {
        let now = clock.now()
        var events: [WatchEvent] = []
        for w in book.markDue(now: now, running: running?.id) {
            await trace?.watch("fire", w, ["count": .number(Double(w.count))])
            events.append(.fired(w))
        }
        for (w, reason) in book.expired(running: running?.id) {
            await trace?.watch("end", w, ["reason": .string(reason.rawValue)])
            events.append(.ended(w, reason, note: reason.note(for: w)))
        }
        startCheckIfIdle()
        schedule()
        for e in events { await onEvent?(e) }
    }

    /// Wartet, bis die laufende Prüfung fertig ist (Tests).
    public func waitForCheck() async {
        while let task = running?.task { await task.value }
    }

    public var isChecking: Bool { running != nil }

    private func startCheckIfIdle() {
        guard !busy, running == nil, let checker, let w = book.takePending() else { return }
        token += 1
        let token = token
        let task = Task { [weak self] in
            let result = await checker(w)
            await self?.finish(w.id, token: token, result)
        }
        running = (w.id, token, task)
    }

    private func finish(_ id: String, token: Int, _ result: WatchCheckResult) async {
        guard running?.token == token else { return }  // abgebrochen (Nutzer-Zug, Stopp): zählt nicht
        running = nil
        var events: [WatchEvent] = []
        if result.outcome == .cancelled {
            book.requeue(id, since: clock.now())
        } else if let (w, hit, end) = book.record(id, outcome: result.outcome) {
            var fields: [String: JSONValue] = [
                "ms": .number(Double(result.ms)), "steps": .number(Double(result.steps)),
                "promptTokens": .number(Double(result.promptTokens)), "outputTokens": .number(Double(result.outputTokens)),
                "tools": .array(result.tools.map(JSONValue.string)),
            ]
            switch result.outcome {
            case .found: fields["found"] = .bool(true); if hit == nil { fields["duplicate"] = .bool(true) }
            case .notFound: fields["found"] = .bool(false)
            case .failed(let error): fields["error"] = .string(error); fields["failures"] = .number(Double(w.failures))
            case .cancelled: break
            }
            await trace?.watch("check", w, fields)
            events.append(.checked(w))
            if let hit { events.append(.hit(w, message: hit, foreign: result.foreign || w.foreign)) }
            if let end {
                await trace?.watch("end", w, ["reason": .string(end.rawValue)])
                events.append(.ended(w, end, note: end.note(for: w)))
            }
        }
        for e in events { await onEvent?(e) }
        await tick()
    }

    private func schedule() {
        timer?.cancel()
        timer = nil
        guard activated, let next = book.nextWake else { return }
        let clock = clock
        timer = Task { [weak self] in
            do { try await clock.sleep(until: next) } catch { return }
            // Eigener Task: ein neuer Wecker bricht nur das Warten ab, nie einen laufenden Tick.
            Task { await self?.tick() }
        }
    }

    static func iso(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        return f.string(from: date)
    }
}
