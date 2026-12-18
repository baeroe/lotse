import Foundation
import Testing
@testable import LotseCore

/// Argumente in Tests kurz schreiben (`["kind": "reminder", "interval_minutes": 20]`).
extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByBooleanLiteral, ExpressibleByDictionaryLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) { self = .object(Dictionary(uniqueKeysWithValues: elements)) }
}

/// Uhr zum Stellen; der Wecker läuft in Tests nicht (`activate` wird nicht gerufen), `tick()` treibt von Hand.
final class ManualWatchClock: WatchClock, @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date
    init(_ date: Date) { self.date = date }
    func now() -> Date { lock.withLock { date } }
    func set(_ d: Date) { lock.withLock { date = d } }
    func advance(minutes: Double) { lock.withLock { date = date.addingTimeInterval(minutes * 60) } }
    func sleep(until date: Date) async throws { throw CancellationError() }
}

/// Prüfungen auf Abruf: liefert der Reihe nach `outcomes` (die letzte wiederholt sich); mit `gate` hält jede an, bis
/// `release()` sie freigibt.
final class FakeChecks: @unchecked Sendable {
    private let lock = NSLock()
    private var outcomes: [WatchCheckResult.Outcome]
    private var _ran: [String] = []
    private var _concurrent = 0
    private var _maxConcurrent = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    var gate = false
    var ran: [String] { lock.withLock { _ran } }
    var maxConcurrent: Int { lock.withLock { _maxConcurrent } }
    var waitingCount: Int { lock.withLock { waiting.count } }

    init(_ outcomes: [WatchCheckResult.Outcome] = [.notFound]) { self.outcomes = outcomes }

    func run(_ w: Watch) async -> WatchCheckResult {
        let outcome: WatchCheckResult.Outcome = lock.withLock {
            _ran.append(w.id)
            _concurrent += 1
            _maxConcurrent = max(_maxConcurrent, _concurrent)
            return outcomes.count > 1 ? outcomes.removeFirst() : outcomes[0]
        }
        if gate {
            await withTaskCancellationHandler {
                await withCheckedContinuation { c in lock.withLock { waiting.append(c) } }
            } onCancel: { self.release() }
        }
        lock.withLock { _concurrent -= 1 }
        if Task.isCancelled { return WatchCheckResult(outcome: .cancelled) }
        return WatchCheckResult(outcome: outcome, ms: 5, steps: 1, promptTokens: 10, outputTokens: 2, tools: ["daybook_list-mails"])
    }

    func release() {
        let all: [CheckedContinuation<Void, Never>] = lock.withLock { let w = waiting; waiting = []; return w }
        for c in all { c.resume() }
    }
}

final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [WatchEvent] = []
    var all: [WatchEvent] { lock.withLock { items } }
    func add(_ e: WatchEvent) { lock.withLock { items.append(e) } }
    var fired: [String] { all.compactMap { if case .fired(let w) = $0 { w.id } else { nil } } }
    var hits: [String] { all.compactMap { if case .hit(_, let m, _) = $0 { m } else { nil } } }
    var ended: [(String, WatchEndReason, String?)] {
        all.compactMap { if case .ended(let w, let r, let n) = $0 { (w.id, r, n) } else { nil } }
    }
}

let berlin = TimeZone(identifier: "Europe/Berlin")!
/// Mittwoch, 16.12.2026, 08:12:40 in Berlin.
let watchStart = ISO8601DateFormatter().date(from: "2026-12-16T08:12:40+01:00")!

func at(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

func reminder(_ title: String = "Wasser", every interval: Int = 20, ends: WatchRequest.EndsAt? = nil, max: Int? = nil) -> WatchRequest {
    WatchRequest(kind: .reminder, title: title, message: "Zeit für ein Glas Wasser.", interval: interval, endsAt: ends, maxCount: max)
}

func check(_ kind: WatchKind = .until, _ title: String = "Mail", every interval: Int = 5, ends: WatchRequest.EndsAt? = nil,
           max: Int? = nil) -> WatchRequest {
    WatchRequest(kind: kind, title: title, check: "Is there a new mail from Ada? Use daybook_list-mails.", interval: interval,
                 endsAt: ends, maxCount: max)
}

struct WatchRig {
    let clock = ManualWatchClock(watchStart)
    let checks: FakeChecks
    let events = EventLog()
    let scheduler: WatchScheduler

    init(_ outcomes: [WatchCheckResult.Outcome] = [.notFound]) async {
        checks = FakeChecks(outcomes)
        scheduler = WatchScheduler(clock: clock, timeZone: berlin)
        let checks = checks, events = events
        await scheduler.configure(check: { await checks.run($0) }, events: { events.add($0) })
    }

    @discardableResult
    func start(_ r: WatchRequest) async throws -> Watch { try await scheduler.start(r, foreign: false).get() }

    /// Uhr vorstellen, fällig Gewordenes erledigen und laufende Prüfungen abwarten.
    func advance(minutes: Double) async {
        clock.advance(minutes: minutes)
        await scheduler.tick()
        await scheduler.waitForCheck()
    }
}

@Suite struct WatchBookTests {
    var book = WatchBook(timeZone: berlin)

    @Test func defaultEnds() throws {
        // until: zwei Stunden.
        #expect(try book.resolveEnd(check(), now: watchStart).get() == watchStart.addingTimeInterval(7200))
        // every/reminder: heute 23:00.
        #expect(try book.resolveEnd(reminder(), now: watchStart).get() == at("2026-12-16T23:00:00+01:00"))
        #expect(try book.resolveEnd(check(.every), now: watchStart).get() == at("2026-12-16T23:00:00+01:00"))
        // 22:30, alle 20 Min.: bis 23:00 keine zwei Läufe mehr → morgen 23:00, begrenzt auf 24 Stunden.
        let late = at("2026-12-16T22:30:00+01:00")
        #expect(try book.resolveEnd(reminder(), now: late).get() == late.addingTimeInterval(24 * 3600))
        // 21:00, alle 60 Min.: zwei Läufe passen noch → heute 23:00.
        #expect(try book.resolveEnd(reminder(every: 60), now: at("2026-12-16T21:00:00+01:00")).get() == at("2026-12-16T23:00:00+01:00"))
        // until mit Intervall über zwei Stunden: mindestens ein Lauf.
        #expect(try book.resolveEnd(check(every: 180), now: watchStart).get() == watchStart.addingTimeInterval(180 * 60))
    }

    @Test func explicitEnds() throws {
        // Uhrzeit heute, vorbei → morgen.
        #expect(try book.resolveEnd(reminder(ends: .clock(hour: 18, minute: 0)), now: watchStart).get() == at("2026-12-16T18:00:00+01:00"))
        #expect(try book.resolveEnd(reminder(ends: .clock(hour: 7, minute: 30)), now: watchStart).get() == at("2026-12-17T07:30:00+01:00"))
        // ISO: in der Vergangenheit, über 24 Stunden, vor dem ersten Lauf → abgelehnt.
        #expect(throws: WatchRefusal("ends_at is in the past. Use a later time or leave ends_at out.")) {
            try book.resolveEnd(reminder(ends: .date(at("2026-12-16T08:00:00+01:00"))), now: watchStart).get()
        }
        #expect(throws: WatchRefusal("ends_at is more than 24 hours away; a watch lives at most 24 hours. Use an earlier end or tell the user.")) {
            try book.resolveEnd(reminder(ends: .date(at("2026-12-17T09:00:00+01:00"))), now: watchStart).get()
        }
        #expect(throws: WatchRefusal("ends_at 08:20 is before the first run at 08:32. Use a shorter interval or a later ends_at, or leave ends_at out.")) {
            try book.resolveEnd(reminder(ends: .clock(hour: 8, minute: 20)), now: watchStart).get()
        }
    }

    @Test mutating func limitsAndTitles() throws {
        for i in 1...WatchBook.maxActive { _ = try book.start(reminder("R\(i)"), now: watchStart, foreign: false).get() }
        #expect(throws: WatchRefusal("At most 10 watches can be active. Stop one first (watch_list, watch_stop).")) {
            try book.start(reminder("R11"), now: watchStart, foreign: false).get()
        }
        _ = book.remove("w1")
        #expect(throws: WatchRefusal("A watch named 'R2' is already active (id w2). Stop it first or choose another title.")) {
            try book.start(reminder("r2"), now: watchStart, foreign: false).get()
        }
        // Ids werden nicht wiederverwendet.
        #expect(try book.start(reminder("Neu"), now: watchStart, foreign: false).get().id == "w11")
        // Titel: gleich ohne Groß/klein, sonst enthalten.
        #expect(book.matching(title: "neu").map(\.id) == ["w11"])
        #expect(book.matching(title: "R1").map(\.id) == ["w10"])  // R1 ist weg, „R10“ enthält es
    }

    @Test func slotsSkipMissedRuns() {
        let w = Watch(id: "w1", kind: .reminder, title: "x", check: nil, message: "m", interval: 20, start: watchStart,
                      end: watchStart.addingTimeInterval(86_000), maxCount: nil, foreign: false)
        #expect(w.nextRun == watchStart.addingTimeInterval(1200))
        #expect(w.slot(after: watchStart.addingTimeInterval(1200)) == watchStart.addingTimeInterval(2400))
        #expect(w.slot(after: watchStart.addingTimeInterval(75 * 60)) == watchStart.addingTimeInterval(80 * 60))
    }
}

@Suite struct WatchSchedulerTests {
    @Test func remindersFireAtIntervalsAndSkipMissed() async throws {
        let rig = await WatchRig()
        let w = try await rig.start(reminder())
        #expect(w.nextRun == watchStart.addingTimeInterval(20 * 60))
        await rig.advance(minutes: 19)
        #expect(rig.events.fired.isEmpty)
        await rig.advance(minutes: 1)
        #expect(rig.events.fired == ["w1"])
        // Mac schlief 55 Minuten: ein Lauf, nicht drei; der nächste wieder im Raster.
        await rig.advance(minutes: 55)
        #expect(rig.events.fired == ["w1", "w1"])
        let now = try #require(await rig.scheduler.watches.first)
        #expect(now.nextRun == watchStart.addingTimeInterval(80 * 60))
        #expect(now.count == 2)
    }

    @Test func reminderEndsAtTimeAndCountWithoutNote() async throws {
        let rig = await WatchRig()
        try await rig.start(reminder("A", every: 30, ends: .clock(hour: 9, minute: 20)))
        try await rig.start(reminder("B", every: 10, max: 2))
        await rig.advance(minutes: 10)  // 08:22:40 B 1
        await rig.advance(minutes: 10)  // 08:32:40 B 2 → Ende (Anzahl)
        await rig.advance(minutes: 10)  // 08:42:40 A 1
        await rig.advance(minutes: 30)  // 09:12:40 A 2; der nächste (09:42:40) läge nach 09:20 → Ende (Zeit)
        #expect(rig.events.fired == ["w2", "w2", "w1", "w1"])
        #expect(rig.events.ended.map(\.0) == ["w2", "w1"])
        #expect(rig.events.ended.map(\.1) == [.count, .endTime])
        #expect(rig.events.ended.allSatisfy { $0.2 == nil })
        #expect(await rig.scheduler.watches.isEmpty)
    }

    @Test func untilEndsWithHitWithoutNote() async throws {
        let rig = await WatchRig([.notFound, .found("Ada hat geschrieben.")])
        try await rig.start(check())
        await rig.advance(minutes: 5)
        #expect(rig.events.hits.isEmpty)
        await rig.advance(minutes: 5)
        #expect(rig.events.hits == ["Ada hat geschrieben."])
        #expect(rig.events.ended.map(\.1) == [.found])
        #expect(rig.events.ended.first?.2 == nil)
        #expect(rig.checks.ran == ["w1", "w1"])
        #expect(await rig.scheduler.watches.isEmpty)
    }

    @Test func untilWithoutHitEndsWithNote() async throws {
        let rig = await WatchRig()
        try await rig.start(check(every: 30))
        for _ in 0..<4 { await rig.advance(minutes: 30) }
        #expect(rig.checks.ran.count == 4)
        #expect(rig.events.ended.map(\.1) == [.endTime])
        #expect(rig.events.ended.first?.2 == "Wache „Mail“ beendet, nichts gefunden.")
    }

    @Test func everyReportsOnlyNewHitsAndEndsAtCount() async throws {
        let rig = await WatchRig([.found("Mail 1"), .found("mail  1"), .found("Mail 2")])
        try await rig.start(check(.every, max: 2))
        await rig.advance(minutes: 5)
        await rig.advance(minutes: 5)  // gleich (Groß/klein, Leerraum): kein neuer Treffer
        #expect(rig.events.hits == ["Mail 1"])
        let w = try #require(await rig.scheduler.watches.first)
        #expect(w.reported == ["Mail 1"])
        #expect(WatchCheckRunner.userMessage(w, time: "[Jetzt: x]") ==
                "Is there a new mail from Ada? Use daybook_list-mails.\n[Jetzt: x]\nAlready reported, do not report again:\n- Mail 1")
        await rig.advance(minutes: 5)
        #expect(rig.events.hits == ["Mail 1", "Mail 2"])
        #expect(rig.events.ended.map(\.1) == [.count])
        #expect(rig.events.ended.first?.2 == nil)
    }

    @Test func threeFailuresEndWithNote() async throws {
        let rig = await WatchRig([.failed("x"), .notFound, .failed("x"), .failed("x"), .failed("x")])
        try await rig.start(check(.every))
        for _ in 0..<4 { await rig.advance(minutes: 5) }
        #expect(rig.events.ended.isEmpty)  // dazwischen ein Erfolg: zählt von vorn
        await rig.advance(minutes: 5)
        #expect(rig.events.ended.map(\.1) == [.failures])
        #expect(rig.events.ended.first?.2 == "Wache „Mail“ beendet: Die Prüfung ist dreimal hintereinander gescheitert.")
    }

    @Test func checksNeverOverlap() async throws {
        let rig = await WatchRig()
        rig.checks.gate = true
        try await rig.start(check(.every, "A"))
        try await rig.start(check(.every, "B"))
        rig.clock.advance(minutes: 5)
        await rig.scheduler.tick()
        while rig.checks.waitingCount < 1 { await Task.yield() }
        #expect(rig.checks.ran == ["w1"])
        #expect(await rig.scheduler.watches.map(\.pending) == [false, true])
        // Noch ein Termin während A läuft: A bekommt keinen zweiten, B bleibt bei einem wartenden.
        rig.clock.advance(minutes: 5)
        await rig.scheduler.tick()
        rig.checks.release()
        while rig.checks.ran.count < 2 { await Task.yield() }
        while rig.checks.waitingCount < 1 { await Task.yield() }
        rig.checks.release()
        await rig.scheduler.waitForCheck()
        #expect(rig.checks.ran == ["w1", "w2"])
        #expect(rig.checks.maxConcurrent == 1)
    }

    @Test func postponedDuringUserTurnRunsOnceAfter() async throws {
        let rig = await WatchRig()
        try await rig.start(check(.every))
        await rig.scheduler.setBusy(true, seq: 1)
        await rig.advance(minutes: 5)
        await rig.advance(minutes: 5)
        await rig.advance(minutes: 5)
        #expect(rig.checks.ran.isEmpty)
        #expect(await rig.scheduler.watches.first?.pending == true)
        await rig.scheduler.setBusy(false, seq: 1)  // veraltet: zählt nicht
        #expect(rig.checks.ran.isEmpty)
        await rig.scheduler.setBusy(false, seq: 2)
        await rig.scheduler.waitForCheck()
        #expect(rig.checks.ran == ["w1"])
        #expect(await rig.scheduler.watches.first?.nextRun == watchStart.addingTimeInterval(20 * 60))
    }

    @Test func userTurnCancelsRunningCheck() async throws {
        let rig = await WatchRig([.found("Treffer")])
        rig.checks.gate = true
        try await rig.start(check())
        rig.clock.advance(minutes: 5)
        await rig.scheduler.tick()
        while rig.checks.waitingCount < 1 { await Task.yield() }
        await rig.scheduler.setBusy(true, seq: 1)
        #expect(await rig.scheduler.isChecking == false)
        #expect(await rig.scheduler.watches.first?.pending == true)
        #expect(rig.events.hits.isEmpty)
        rig.checks.gate = false
        await rig.scheduler.setBusy(false, seq: 2)
        await rig.scheduler.waitForCheck()
        #expect(rig.events.hits == ["Treffer"])
        #expect(rig.checks.ran == ["w1", "w1"])
    }

    @Test func stopEndsWatchAndRunningCheck() async throws {
        let rig = await WatchRig()
        rig.checks.gate = true
        try await rig.start(check())
        try await rig.start(reminder())
        rig.clock.advance(minutes: 5)
        await rig.scheduler.tick()
        while rig.checks.waitingCount < 1 { await Task.yield() }
        let stopped = await rig.scheduler.stop(["w1", "w9"])
        #expect(stopped.map(\.id) == ["w1"])
        #expect(await rig.scheduler.isChecking == false)
        #expect(rig.events.ended.map(\.1) == [.stopped])
        #expect(await rig.scheduler.watches.map(\.id) == ["w2"])
    }

    @Test func foreignStartMarksHits() async throws {
        let rig = await WatchRig([.found("x")])
        _ = try await rig.scheduler.start(check(), foreign: true).get()
        await rig.advance(minutes: 5)
        #expect(rig.events.all.contains { if case .hit(_, _, true) = $0 { true } else { false } })
    }
}

@Suite struct WatchToolsTests {
    struct Rig {
        let log = CallLog()
        let clock = ManualWatchClock(watchStart)
        let scheduler: WatchScheduler
        let executor: ToolExecutor
        init(approvals: ApprovalSettings = ApprovalSettings()) {
            scheduler = WatchScheduler(clock: clock, timeZone: berlin)
            executor = ToolExecutor(providers: [WatchTools(scheduler: scheduler, isTainted: { false })],
                                    policy: { ApprovalPolicy(approvals: approvals) }, announcer: FakeAnnouncer(log: log),
                                    confirmer: FakeConfirmer(log: log))
        }
        func call(_ name: String, _ args: [String: JSONValue]) async -> ToolResult {
            await executor.execute(ToolCall(id: "1", name: name, arguments: .object(args)))
        }
    }

    @Test func parseValidatesArguments() throws {
        func p(_ a: [String: JSONValue]) -> Result<WatchRequest, WatchRefusal> { WatchRequest.parse(.object(a), timeZone: berlin) }
        let base: [String: JSONValue] = ["kind": "reminder", "title": "Wasser", "message": "Trink was.", "interval_minutes": 20]
        #expect(try p(base).get() == WatchRequest(kind: .reminder, title: "Wasser", message: "Trink was.", interval: 20))
        #expect(try p(base.merging(["interval_minutes": "15", "ends_at": "18:30", "max_count": 3]) { $1 }).get()
                == WatchRequest(kind: .reminder, title: "Wasser", message: "Trink was.", interval: 15, endsAt: .clock(hour: 18, minute: 30), maxCount: 3))
        #expect(try p(base.merging(["ends_at": "2026-12-16T18:30"]) { $1 }).get().endsAt == .date(at("2026-12-16T18:30:00+01:00")))
        #expect(try p(base.merging(["ends_at": "2026-12-16T18:30:00Z"]) { $1 }).get().endsAt == .date(at("2026-12-16T18:30:00Z")))
        // Feld, erwartet, bekommen und der nächste Schritt (`ToolError`).
        func refused(_ problem: String, _ next: String = "Correct the arguments and call watch_start again.") -> Result<WatchRequest, WatchRefusal> {
            .failure(WatchRefusal("Invalid arguments for watch_start: \(problem). \(next)"))
        }
        let fill = "Fill in the missing values (from another tool's result or by asking the user; do not invent them) and call watch_start again."
        #expect(p(base.merging(["kind": "sometimes"]) { $1 }) == refused(#"kind must be one of until, every, reminder (got string "sometimes")"#))
        #expect(p(base.filter { $0.key != "kind" }) == refused("kind is missing (required): until, every, reminder", fill))
        #expect(p(base.merging(["title": " \n "]) { $1 }) == refused("title is missing (required): a short name the user can refer to", fill))
        #expect(p(base.merging(["message": ""]) { $1 }) == refused("message is missing (required): for kind reminder, what to tell the user", fill))
        #expect(p(base.merging(["kind": "until"]) { $1 }) == refused("check is missing (required): for kind until, what to check, naming the tool to use", fill))
        #expect(p(base.filter { $0.key != "interval_minutes" })
                == refused("interval_minutes is missing (required): minutes between runs, 1 to 1440; ask the user if they did not say how often", fill))
        for (bad, got): (JSONValue, String) in [(0, "number 0"), (1441, "number 1441"), (2.5, "number 2.5"), ("oft", #"string "oft""#)] {
            #expect(p(base.merging(["interval_minutes": bad]) { $1 }) == refused("interval_minutes must be an integer from 1 to 1440 (got \(got))"))
        }
        #expect(p(base.merging(["max_count": 0]) { $1 }) == refused("max_count must be an integer from 1 to 1000 (got number 0)"))
        #expect(p(base.merging(["ends_at": "25:00"]) { $1 }) == refused(#"ends_at must be a local time HH:MM or an ISO 8601 date-time (got string "25:00")"#))
        #expect(WatchRequest.parse(.array([]), timeZone: berlin) == refused("arguments must be a JSON object (got an array)"))
        // Steuerzeichen raus, Titel gekürzt; until ignoriert max_count.
        #expect(try p(base.merging(["title": "Was\u{7}ser\nTrinken"]) { $1 }).get().title == "Was ser Trinken")
        #expect(try p(base.merging(["title": .string(String(repeating: "x", count: 80))]) { $1 }).get().title.count == 61)
        #expect(try p(["kind": "until", "title": "M", "check": "c", "interval_minutes": 5, "max_count": 2]).get().maxCount == nil)
    }

    @Test func startListStopAnnouncedAndCountAsWrites() async throws {
        let r = Rig()
        let started = await r.call(WatchTools.start, ["kind": "reminder", "title": "Wasser", "message": "Zeit für ein Glas Wasser.",
                                                       "interval_minutes": 20])
        #expect(started.text == "Watch 'Wasser' every 20 min until 23:00 (reminder). First at 08:32. Id: w1.")
        let mail = await r.call(WatchTools.start, ["kind": "until", "title": "Mail von Ada", "check": "Mail from Ada? Use daybook_list-mails.",
                                                   "interval_minutes": 5, "ends_at": "09:00"])
        #expect(mail.text == "Watch 'Mail von Ada' every 5 min until 09:00 (checks until the first hit). First at 08:17. Id: w2.")
        let list = await r.call(WatchTools.list, [:])
        #expect(list.text == """
            Active watches (2):
            - w1 'Wasser': reminder, every 20 min, next 08:32, until 23:00. Message: Zeit für ein Glas Wasser.
            - w2 'Mail von Ada': checks until the first hit, every 5 min, next 08:17, until 09:00. Check: Mail from Ada? Use daybook_list-mails.
            """)
        #expect(await r.call(WatchTools.stop, ["title": "wasser"]).text == "Stopped the watch 'Wasser' (w1).")
        #expect(await r.call(WatchTools.stop, ["all": true]).text == "Stopped the watch 'Mail von Ada' (w2).")
        #expect(await r.call(WatchTools.list, [:]).text == "No active watches.")
        // Start und Stopp nur angekündigt, Liste frei; Start/Stopp zählen für den Schutz als schreibend.
        #expect(r.log.entries == ["announce", "announce", "announce", "announce"])
        let startWrites = await r.executor.isWrite(WatchTools.start), stopWrites = await r.executor.isWrite(WatchTools.stop)
        #expect(startWrites && stopWrites)
        #expect(await !r.executor.isWrite(WatchTools.list))
        #expect(await r.executor.writeState.claimUncovered == false)
    }

    @Test func stopSelectsByIdTitleOrRejects() async throws {
        let r = Rig()
        for t in ["Wassertrinken", "Mail Ada", "Mail Bob"] {
            _ = await r.call(WatchTools.start, ["kind": "reminder", "title": .string(t), "message": "m", "interval_minutes": 10])
        }
        let ambiguous = await r.call(WatchTools.stop, ["title": "mail"])
        #expect(ambiguous.isError && ambiguous.text == "'mail' matches several watches: 'Mail Ada' (w2), 'Mail Bob' (w3). Use the id.")
        #expect(await r.call(WatchTools.stop, ["title": "Wasser"]).text == "Stopped the watch 'Wassertrinken' (w1).")
        #expect(await r.call(WatchTools.stop, ["id": "W3"]).text == "Stopped the watch 'Mail Bob' (w3).")
        let missing = await r.call(WatchTools.stop, ["id": "w9"])
        #expect(missing.isError && missing.text == "No active watch has the id w9. Active: 'Mail Ada' (w2). Use one of these ids or titles; do not guess.")
        #expect(await r.call(WatchTools.stop, [:]).text.hasPrefix("Invalid arguments for watch_stop: id, title or all is missing (required): one of them; ids and titles are in the [Watches: …] line or come from watch_list."))
        let limit = await r.call(WatchTools.start, ["kind": "reminder", "title": "Mail Ada", "message": "m", "interval_minutes": 10])
        #expect(limit.isError && limit.text.hasPrefix("A watch named 'Mail Ada' is already active (id w2)."))
    }

    @Test func invalidStartIsNotAnnounced() async {
        let r = Rig()
        let res = await r.call(WatchTools.start, ["kind": "reminder", "title": "x", "interval_minutes": 20])
        #expect(res.isError && res.text.hasPrefix("Invalid arguments for watch_start: message is missing (required): for kind reminder, what to tell the user."))
        #expect(r.log.entries.isEmpty)
        #expect(await r.scheduler.watches.isEmpty)
    }

    @Test func taintedTurnMarksWatch() async throws {
        let scheduler = WatchScheduler(clock: ManualWatchClock(watchStart), timeZone: berlin)
        let tools = WatchTools(scheduler: scheduler, isTainted: { true })
        _ = await tools.run(ToolCall(id: "1", name: WatchTools.start, arguments: .object(
            ["kind": "reminder", "title": "x", "message": "m", "interval_minutes": 5])))
        #expect(await scheduler.watches.first?.foreign == true)
    }
}

@Suite struct WatchCheckTests {
    static let settings: Settings = {
        var s = Settings()
        s.language = "de"
        return s
    }()

    static func watch(kind: WatchKind = .until, reported: [String] = [], foreign: Bool = false) -> Watch {
        var w = Watch(id: "w1", kind: kind, title: "Mail", check: "Is there a mail from Ada? Use read.", message: nil, interval: 5,
                      start: watchStart, end: watchStart.addingTimeInterval(7200), maxCount: nil, foreign: foreign)
        w.reported = reported
        return w
    }

    /// Werkzeuge wie in der App: lesend (frei), Bildschirm, schreibend, MCP lesend ohne Freigabe, Skript lesend, Wachen.
    static func executor(log: CallLog = CallLog(), approvals: ApprovalSettings = ApprovalSettings()) -> (ToolExecutor, FakeProvider) {
        let tools = FakeProvider(names: ["read", "screenshot", "write", "mcp_read", "script_read", "mcp_write"],
                                 readOnly: ["read", "screenshot", "mcp_read", "script_read"], log: log, action: { call in
            switch call.name {
            case "mcp_read", "mcp_write": ActionDescription(kind: .mcp, summary: "MCP")
            case "script_read": ActionDescription(kind: .script, summary: "Tool", scriptConfirm: .never)
            case "write": ActionDescription(kind: .openApp, summary: "Öffne")
            default: ActionDescription(kind: .look, summary: "Lese")
            }
        }, result: { call in .ok("result of \(call.name)", observation: true) })
        let watches = WatchTools(scheduler: WatchScheduler(clock: ManualWatchClock(watchStart), timeZone: berlin), isTainted: { false })
        let e = ToolExecutor(providers: [tools, watches], policy: { ApprovalPolicy(approvals: approvals) }, announcer: FakeAnnouncer(log: log),
                             confirmer: FakeConfirmer(log: log), background: true)
        return (e, tools)
    }

    static func runner(_ llm: FakeLLM, _ e: ToolExecutor, timeout: Duration = WatchCheckRunner.timeout) -> WatchCheckRunner {
        WatchCheckRunner(llm: llm, executor: e, settings: { settings }, prompt: { "SYSTEM" }, now: { watchStart }, timeZone: berlin,
                         timeout: timeout)
    }

    static func report(_ found: JSONValue, _ message: String? = nil) -> ChatChunk {
        var args: [String: JSONValue] = ["found": found]
        if let message { args["message"] = .string(message) }
        return .toolCall(ToolCall(id: "r", name: WatchCheckRunner.reportTool, arguments: .object(args)))
    }

    @Test func reportParsing() {
        #expect(WatchReport.parse(["found": true, "message": " Ada hat\ngeschrieben. "]) == .success(WatchReport(found: true, message: "Ada hat geschrieben.")))
        #expect(WatchReport.parse(["found": "false"]) == .success(WatchReport(found: false, message: "")))
        #expect(WatchReport.parse(["found": true]) == .failure(WatchRefusal(WatchReport.invalid)))
        #expect(WatchReport.parse(["message": "x"]) == .failure(WatchRefusal(WatchReport.invalid)))
        #expect(WatchReport.parse(["found": "vielleicht", "message": "x"]) == .failure(WatchRefusal(WatchReport.invalid)))
    }

    @Test func offersOnlyReadOnlyToolsThatNeedNoQuestion() async {
        let (e, _) = Self.executor()
        await e.beginTurn(userText: "check")
        // Auto vor Fremdinhalt: lesendes MCP und Skript-Tool mit `never` sind frei → da.
        #expect(await e.backgroundSpecs(excluding: WatchCheckRunner.excluded).map(\.name) == ["read", "mcp_read", "script_read"])
        // Nach Fremdinhalt bleiben lesende MCP- und Skript-Tools frei → weiter da.
        await e.beginTurn(userText: "check", taintedHistory: true)
        #expect(await e.backgroundSpecs(excluding: WatchCheckRunner.excluded).map(\.name) == ["read", "mcp_read", "script_read"])
        // „Alles fragen“: MCP fragt immer → weg.
        let (strict, _) = Self.executor(approvals: ApprovalSettings(level: .askAll))
        await strict.beginTurn(userText: "check")
        #expect(await strict.backgroundSpecs(excluding: WatchCheckRunner.excluded).map(\.name) == ["read", "script_read"])
        // Bypass kündigt nur an: alles Lesende außer Bildschirm und Wachen.
        var quiet = ApprovalSettings()
        quiet.level = .bypass
        let (q, _) = Self.executor(approvals: quiet)
        await q.beginTurn(userText: "check", taintedHistory: true)
        #expect(await q.backgroundSpecs(excluding: WatchCheckRunner.excluded).map(\.name) == ["read", "mcp_read", "script_read"])
    }

    @Test func backgroundExecutorRefusesInsteadOfAsking() async {
        let log = CallLog()
        let (e, tools) = Self.executor(log: log)
        await e.beginTurn(userText: "check", taintedHistory: true)  // nach Fremdinhalt fragt „Auto“ bei schreibendem MCP
        let res = await e.execute(ToolCall(id: "1", name: "mcp_write", arguments: .object([:])))
        #expect(res.isError && res.text == ToolExecutor.needsUser)
        #expect(!log.entries.contains("confirm") && tools.runs.isEmpty)
        _ = await e.execute(ToolCall(id: "2", name: "write", arguments: .object([:])))
        #expect(!log.entries.contains("announce"))  // ohne Ankündigung
    }

    @Test func checkWithToolThenReport() async throws {
        let (e, tools) = Self.executor()
        let llm = FakeLLM([
            .chunks([.toolCall(ToolCall(id: "1", name: "read", arguments: .object([:]))), .done(ChatStats(promptTokens: 100, outputTokens: 5))]),
            .chunks([Self.report(true, "Ada hat geschrieben."), .done(ChatStats(promptTokens: 120, outputTokens: 7))]),
        ])
        let result = await Self.runner(llm, e).run(Self.watch())
        #expect(result.outcome == .found("Ada hat geschrieben."))
        #expect(result.steps == 2 && result.promptTokens == 220 && result.outputTokens == 12 && result.tools == ["read"])
        #expect(result.foreign)  // das Ergebnis von `read` war Fremdinhalt
        #expect(tools.runs.map(\.name) == ["read"])
        let first = try #require(llm.requests.first)
        #expect(first.messages.first?.content == "SYSTEM\n\n" + WatchCheckRunner.instruction)
        #expect(first.messages.last?.content == "Is there a mail from Ada? Use read.\n[Jetzt: Mittwoch, 16.12.2026, 08:12]")
        #expect(first.tools.map(\.name) == ["read", "mcp_read", "script_read", WatchCheckRunner.reportTool])
        // Nach dem Fremdinhalt bleiben die lesenden MCP- und Skript-Tools.
        #expect(llm.requests.last?.tools.map(\.name) == ["read", "mcp_read", "script_read", WatchCheckRunner.reportTool])
    }

    @Test func plainTextAndInvalidReportGetAnotherStep() async {
        let (e, _) = Self.executor()
        let llm = FakeLLM([
            .chunks([.text("Keine Mail."), .done(ChatStats())]),
            .chunks([Self.report(true), .done(ChatStats())]),
            .chunks([Self.report(false), .done(ChatStats())]),
        ])
        let result = await Self.runner(llm, e).run(Self.watch())
        #expect(result.outcome == .notFound)
        #expect(llm.requests[1].messages.last?.content == WatchCheckRunner.reportHint)
        #expect(llm.requests[2].messages.last?.content == WatchReport.invalid)
    }

    @Test func toolsOutsideTheSelectionNeverRun() async {
        let (e, tools) = Self.executor()
        let llm = FakeLLM([
            .chunks([.toolCall(ToolCall(id: "1", name: "write", arguments: .object([:]))),
                     .toolCall(ToolCall(id: "2", name: "screenshot", arguments: .object([:]))),
                     .toolCall(ToolCall(id: "3", name: WatchTools.start, arguments: .object([:]))), .done(ChatStats())]),
            .chunks([Self.report(false), .done(ChatStats())]),
        ])
        let result = await Self.runner(llm, e).run(Self.watch())
        #expect(result.outcome == .notFound)
        #expect(tools.runs.isEmpty)
        #expect(llm.requests[1].messages.suffix(3).map(\.content) == Array(repeating: WatchCheckRunner.notOffered, count: 3))
    }

    @Test func failsWithoutReportAfterStepLimit() async {
        let (e, _) = Self.executor()
        let llm = FakeLLM([.chunks([.text("Hm."), .done(ChatStats())])])
        let result = await Self.runner(llm, e).run(Self.watch())
        #expect(result.outcome == .failed("no watch_report after 6 steps"))
        #expect(llm.requests.count == WatchCheckRunner.maxSteps)
    }

    @Test func modelErrorAndTimeoutFail() async {
        let (e, _) = Self.executor()
        let down = await Self.runner(FakeLLM([.fail(LLMError.unreachable("x"))]), e).run(Self.watch())
        #expect(down.outcome == .failed("model unreachable"))
        let slow = FakeLLM([.chunks([.text("…"), .done(ChatStats())])])
        slow.beforeChunk = { _ in try? await Task.sleep(for: .seconds(30)) }
        let result = await Self.runner(slow, e, timeout: .milliseconds(100)).run(Self.watch())
        guard case .failed(let message) = result.outcome else { Issue.record("\(result.outcome)"); return }
        #expect(message.hasPrefix("timeout after"))
    }

    @Test func everyCheckStartsTaintedWithReportedHits() async {
        let (e, _) = Self.executor()
        let llm = FakeLLM([.chunks([Self.report(false), .done(ChatStats())])])
        _ = await Self.runner(llm, e).run(Self.watch(kind: .every, reported: ["Mail 1"]))
        #expect(llm.requests.first?.tools.map(\.name) == ["read", "mcp_read", "script_read", WatchCheckRunner.reportTool])
        #expect(llm.requests.first?.messages.last?.content.hasSuffix("Already reported, do not report again:\n- Mail 1") == true)
    }
}

@Suite struct WatchNoticeTests {
    static let w = Watch(id: "w1", kind: .reminder, title: "Wasser", check: nil, message: "Zeit für ein Glas Wasser.", interval: 20,
                         start: watchStart, end: at("2026-12-16T23:00:00+01:00"), maxCount: nil, foreign: false)

    @Test func noticesAndHistoryText() {
        let fired = WatchNotice.from(.fired(Self.w))
        #expect(fired == WatchNotice(watchID: "w1", title: "Wasser", text: "Zeit für ein Glas Wasser.", record: true, foreign: false))
        #expect(fired?.historyText == "[Wache „Wasser“] Zeit für ein Glas Wasser.")
        let until = Watch(id: "w2", kind: .until, title: "Mail", check: "c", message: nil, interval: 5, start: watchStart,
                          end: watchStart.addingTimeInterval(7200), maxCount: nil, foreign: false)
        #expect(WatchNotice.from(.hit(until, message: "Da.", foreign: true))
                == WatchNotice(watchID: nil, title: "Mail", text: "Da.", record: true, foreign: true))
        #expect(WatchNotice.from(.ended(until, .endTime, note: "Wache „Mail“ beendet, nichts gefunden."))
                == WatchNotice(watchID: nil, title: "Mail", text: "Wache „Mail“ beendet, nichts gefunden.", record: false, foreign: false))
        #expect(WatchNotice.from(.ended(Self.w, .stopped, note: nil)) == nil)
        #expect(WatchNotice.from(.checked(until)) == nil)
    }

    @Test func historyGetsOneAssistantEntry() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-watch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("history.jsonl")
        let history = ConversationHistory(fileURL: file, now: { watchStart })
        await history.recordTurn(user: "Erinner mich", answer: "Mache ich.", foreign: false)
        await history.recordNotice("[Wache „Wasser“] Trink was.", foreign: true)
        let entries = await history.recent()
        #expect(entries.map(\.role) == [.user, .assistant, .assistant])
        #expect(entries.last == HistoryEntry(role: .assistant, text: "[Wache „Wasser“] Trink was.", time: watchStart, foreign: true))
        let reloaded = ConversationHistory(fileURL: file, now: { watchStart })
        await reloaded.load()
        #expect(await reloaded.recent() == entries)
    }

    @Test func menuModel() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = berlin
        var pending = Watch(id: "w2", kind: .until, title: "Mail", check: "c", message: nil, interval: 5, start: watchStart,
                            end: at("2026-12-17T01:00:00+01:00"), maxCount: nil, foreign: false)
        pending.pending = true
        #expect(WatchMenu.entries([], now: watchStart, calendar: calendar).isEmpty)
        #expect(WatchMenu.title(count: 2) == "Wachen (2)")
        #expect(WatchMenu.entries([Self.w, pending], now: watchStart, calendar: calendar) == [
            .info("Wasser – Erinnerung alle 20 Min., nächste 08:32, bis 23:00"), .stop(id: "w1"),
            .info("Mail – bis zum Treffer alle 5 Min., läuft gleich, bis morgen 01:00"), .stop(id: "w2"),
            .separator, .stopAll,
        ])
    }
}

/// Zeile „[Wachen: …]“ im Nutzer-Zug: ohne sie schaltete das Modell bei „Hör mit dem Wasser auf“ etwas aus, statt die Wache
/// zu beenden.
@Suite struct WatchContextLineTests {
    static func scheduler() async throws -> WatchScheduler {
        let s = WatchScheduler(clock: ManualWatchClock(watchStart), timeZone: berlin)
        _ = try await s.start(WatchRequest(kind: .reminder, title: "Wasser", message: "Trinken", interval: 20), foreign: false).get()
        _ = try await s.start(WatchRequest(kind: .until, title: "Mail \"von\" Ada", check: "c", interval: 5), foreign: false).get()
        _ = try await s.start(WatchRequest(kind: .every, title: "Tickets", check: "c", interval: 120, endsAt: .clock(hour: 7, minute: 0)), foreign: false).get()
        return s
    }

    @Test func emptyWithoutWatches() async {
        let s = WatchScheduler(clock: ManualWatchClock(watchStart), timeZone: berlin)
        #expect(await s.contextLine(variant: .de) == "")
    }

    @Test func listsTitlesKindsAndEnds() async throws {
        let s = try await Self.scheduler()
        #expect(await s.contextLine(variant: .de) == #"[Wachen: „Wasser“ (w1) Erinnerung alle 20 min bis 23:00; „Mail \"von\" Ada“ (w2) bis zum Treffer (prüft alle 5 min, längstens bis 10:12); „Tickets“ (w3) jeder Treffer (prüft alle 2 h bis morgen 07:00)]"#)
        #expect(await s.contextLine(variant: .en) == #"[Watches: "Wasser" (w1) reminder every 20 min until 23:00; "Mail \"von\" Ada" (w2) until the first hit (checks every 5 min, at most until 10:12); "Tickets" (w3) every hit (checks every 2 h until tomorrow 07:00)]"#)
    }

    /// Nach der Zeitzeile, nur im laufenden Zug (nicht im Verlauf), ohne Fremdinhalt-Marke; Fassung wie die Zeitzeile.
    @Test func agentAddsTheLineToTheTurn() async throws {
        let s = try await Self.scheduler()
        _ = await s.stop(["w2", "w3"])
        let llm = FakeLLM([.chunks([.text("ok")])])
        let executor = ToolExecutor(providers: [], policy: { ApprovalPolicy() }, announcer: FakeAnnouncer(), confirmer: FakeConfirmer())
        var settings = Settings()
        settings.language = "en"
        let fixed = settings
        let history = ConversationHistory(fileURL: nil)
        let agent = AgentLoop(llm: llm, executor: executor, settings: { fixed }, history: history,
                              now: { watchStart }, timeZone: berlin, watches: s)
        for await _ in agent.run(userText: "Stop the water", context: .none) {}
        #expect(llm.requests[0].messages.last?.content
                == "Stop the water\n[Now: Wednesday, 12/16/2026, 08:12]\n[Watches: \"Wasser\" (w1) reminder every 20 min until 23:00]")
        #expect(await history.entries.map(\.text) == ["Stop the water", "ok"])
        #expect(await history.entries.map(\.foreign) == [false, false])
    }
}
