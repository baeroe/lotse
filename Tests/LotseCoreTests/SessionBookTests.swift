import Foundation
import Testing
@testable import LotseCore

@Suite struct SessionBookTests {
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var t = Date(timeIntervalSince1970: 1_000_000)
        var now: Date { lock.withLock { t } }
        func advance(_ s: TimeInterval) { lock.withLock { t += s } }
    }

    func book(_ clock: Clock) -> SessionBook { SessionBook(now: { clock.now }) }

    func report(_ state: SessionReport.State, id: String = "s1", agent: String = "claude", pid: Int32? = nil, pane: String? = nil,
                cwd: String? = "/Users/x/shop") -> SessionReport {
        SessionReport(agent: agent, state: state, id: id, folder: cwd, pid: pid, pane: pane)
    }

    @Test func hookEventsBecomeNoticesOnlyOnChange() throws {
        let clock = Clock(), b = book(clock)
        let start = b.report(report(.idle))
        #expect(start?.previous == nil && start?.session.state == .idle && start?.notice(.init()) == nil)
        clock.advance(1)
        #expect(b.report(report(.working))?.notice(.init()) == nil)
        clock.advance(1)
        let waiting = try #require(b.report(report(.waiting)))
        #expect(waiting.notice(.init()) == Notice.Draft(source: "claude", title: "shop", text: "wartet auf dich", priority: 4))
        #expect(b.report(report(.waiting))?.notice(.init()) == nil)  // gleicher Zustand: keine zweite Meldung
        clock.advance(1)
        #expect(b.report(report(.done))?.notice(.init()) == Notice.Draft(source: "claude", title: "shop", text: "ist fertig", priority: 3))
        #expect(b.report(report(.done))?.notice(.init(waiting: true, done: true)) == nil)
        // Abgeschaltet: keine Meldung.
        clock.advance(1)
        #expect(b.report(report(.waiting))?.notice(.init(waiting: false, done: true)) == nil)
        // Ende: weg, ohne Meldung.
        #expect(b.report(report(.ended)) == nil)
        #expect(b.sessions.isEmpty)
    }

    @Test func herdrListIsSilentEventsAreNot() throws {
        let clock = Clock(), b = book(clock)
        b.herdrSnapshot([HerdrAgent(paneID: "w1:p1", agent: "claude", name: "lotse", status: "blocked", folder: "/x/lotse")])
        #expect(b.sessions.map(\.state) == [.waiting])
        clock.advance(1)
        #expect(b.herdrStatus(pane: "w1:p1", agent: "claude", status: "working")?.notice(.init()) == nil)
        clock.advance(1)
        #expect(b.herdrStatus(pane: "w1:p1", agent: "claude", status: "done")?.notice(.init())?.text == "ist fertig")
        // Neues Pane erst aus dem Ereignis: Liste ohne Zustand, das Ereignis bleibt ein Wechsel.
        b.herdrSnapshot([HerdrAgent(paneID: "w1:p1", agent: "claude", name: "lotse", status: "done"),
                         HerdrAgent(paneID: "w1:p2", agent: "codex", name: "shop", status: "blocked")], statesForNew: false)
        clock.advance(1)
        let change = try #require(b.herdrStatus(pane: "w1:p2", agent: "codex", status: "blocked"))
        #expect(change.previous == .unknown)
        #expect(change.notice(.init()) == Notice.Draft(source: "codex", title: "shop", text: "wartet auf dich", priority: 4))
        // Pane weg → Sitzung weg.
        b.herdrSnapshot([])
        #expect(b.sessions.isEmpty)
    }

    @Test func hookInHerdrPaneMergesAndNotifiesOnce() throws {
        let clock = Clock(), b = book(clock)
        b.herdrSnapshot([HerdrAgent(paneID: "w1:p1", agent: "claude", name: "lotse Meldungen", status: "working", folder: "/x/lotse")])
        clock.advance(1)
        let first = try #require(b.herdrStatus(pane: "w1:p1", agent: "claude", status: "blocked"))
        #expect(first.notice(.init()) != nil)
        clock.advance(1)
        let second = try #require(b.report(report(.waiting, pid: 4242, pane: "w1:p1", cwd: "/x/lotse")))
        #expect(second.session.id == "herdr:w1:p1")
        #expect(second.notice(.init()) == nil)  // herdr meldete das Warten schon
        let s = try #require(b.sessions.first)
        #expect(b.sessions.count == 1)
        #expect(s.name == "lotse Meldungen" && s.pid == 4242 && s.pane == "w1:p1" && s.sources == [.herdr, .hook])
    }

    @Test func processesMergeWithHooksAndHerdr() {
        let clock = Clock(), b = book(clock)
        b.herdrSnapshot([HerdrAgent(paneID: "w1:p1", agent: "claude", name: "lotse", status: "idle", folder: "/x/lotse")])
        _ = b.report(report(.working, id: "abc", pid: 100, cwd: "/x/shop"))
        b.processSnapshot([AgentProcess(pid: 100, ppid: 1, agent: "claude", folder: "/x/shop"),
                           AgentProcess(pid: 200, ppid: 1, agent: "claude", folder: "/x/lotse"),
                           AgentProcess(pid: 300, ppid: 1, agent: "codex", folder: "/x/other")], alive: { _ in true })
        let sessions = b.sessions
        #expect(sessions.count == 3)
        #expect(sessions.map(\.state) == [.working, .idle, .unknown])
        #expect(sessions[0].id == "hook:abc" && sessions[0].sources == [.hook, .process])
        #expect(sessions[1].id == "herdr:w1:p1" && sessions[1].pid == 200)
        #expect(sessions[2].id == "process:300" && sessions[2].name == "other" && sessions[2].agent == "codex")
    }

    @Test func endedProcessesAndOldHooksDisappear() {
        let clock = Clock(), b = book(clock)
        _ = b.report(report(.working, id: "a", pid: 100))
        _ = b.report(report(.working, id: "b"))
        b.processSnapshot([], alive: { $0 != 100 })
        #expect(b.sessions.map(\.id) == ["hook:b"])
        clock.advance(SessionBook.maxAge - 1)
        b.processSnapshot([], alive: { _ in true })
        #expect(b.sessions.count == 1)
        clock.advance(2)
        b.processSnapshot([], alive: { _ in true })
        #expect(b.sessions.isEmpty)
    }

    @Test func orderWaitingFirstNewestFirst() {
        let clock = Clock(), b = book(clock)
        _ = b.report(report(.done, id: "d"))
        clock.advance(1)
        _ = b.report(report(.working, id: "w1"))
        clock.advance(1)
        _ = b.report(report(.waiting, id: "x"))
        clock.advance(1)
        _ = b.report(report(.working, id: "w2"))
        #expect(b.sessions.map(\.id) == ["hook:x", "hook:w2", "hook:w1", "hook:d"])
        let pills = SessionPills.visible(b.sessions, limit: 2)
        #expect(pills.shown.map(\.id) == ["hook:x", "hook:w2"] && pills.more == 2)
    }

    /// Pills nur eingeschaltet, mit Sitzungen, beim Zuhören ohne offene Rückfrage oder in Ruhe angetippt; nie beim Erkennen
    /// (losgelassen), Arbeiten oder über einer Antwort.
    @Test func pillsShownOnlyWhileListeningOrTapped() {
        let listening = IslandMode.listening(transcript: "")
        #expect(SessionPills.shown(mode: listening, confirming: false, tapped: false, enabled: true, count: 1))
        #expect(!SessionPills.shown(mode: listening, confirming: true, tapped: false, enabled: true, count: 1))
        #expect(!SessionPills.shown(mode: listening, confirming: false, tapped: false, enabled: false, count: 1))
        #expect(!SessionPills.shown(mode: listening, confirming: false, tapped: false, enabled: true, count: 0))
        #expect(!SessionPills.shown(mode: .idle, confirming: false, tapped: false, enabled: true, count: 3))
        #expect(SessionPills.shown(mode: .idle, confirming: false, tapped: true, enabled: true, count: 3))
        #expect(!SessionPills.shown(mode: .recognizing(transcript: "x"), confirming: false, tapped: true, enabled: true, count: 3))
        #expect(!SessionPills.shown(mode: .working(user: "x", status: "", text: ""), confirming: false, tapped: true, enabled: true, count: 3))
        #expect(!SessionPills.shown(mode: .answer(user: "x", text: "y"), confirming: false, tapped: true, enabled: true, count: 3))
    }

    @Test func pillNamesAreShort() {
        #expect(SessionPills.shortName("lotse") == "lotse")
        #expect(SessionPills.shortName("Ticket-Sync für SHOP und BILL") == "Ticket-Sync für S…")
        #expect(SessionPills.shortName("abc def", max: 5) == "abc…")
        #expect(SessionPills.shortName(String(repeating: "x", count: 18)).count == 18)
    }

    @Test func namesAreForeignText() {
        let b = SessionBook()
        _ = b.report(SessionReport(agent: "claude", state: .working, id: "z", name: "böse\nZeile\u{202E}" + String(repeating: "x", count: 100)))
        let name = b.sessions.first?.name ?? ""
        #expect(!name.contains("\n") && !name.contains("\u{202E}") && name.count == AgentSession.maxName && name.hasSuffix("…"))
    }

    @Test func displayFolder() {
        #expect(AgentSession.displayFolder("/Users/x/dev", home: "/Users/x") == "~/dev")
        #expect(AgentSession.displayFolder("/Users/xy", home: "/Users/x") == "/Users/xy")
        #expect(AgentSession.displayFolder("/Users/x", home: "/Users/x") == "~")
    }

    @Test func herdrStates() {
        #expect(AgentSession.State(herdr: "blocked") == .waiting)
        #expect(AgentSession.State(herdr: "idle") == .idle)
        #expect(AgentSession.State(herdr: "seltsam") == .unknown)
    }
}
