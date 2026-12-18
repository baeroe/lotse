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

    func report(_ state: SessionReport.State, id: String = "s1", agent: String = "claude", pid: Int32? = nil,
                cwd: String? = "/Users/x/shop") -> SessionReport {
        SessionReport(agent: agent, state: state, id: id, folder: cwd, pid: pid)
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

    @Test func endedProcessesAndOldHooksDisappear() {
        let clock = Clock(), b = book(clock)
        _ = b.report(report(.working, id: "a", pid: 100))
        _ = b.report(report(.working, id: "b"))
        b.prune(alive: { $0 != 100 })
        #expect(b.sessions.map(\.id) == ["b"])
        clock.advance(SessionBook.maxAge - 1)
        b.prune(alive: { _ in true })
        #expect(b.sessions.count == 1)
        clock.advance(2)
        b.prune(alive: { _ in true })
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
        #expect(b.sessions.map(\.id) == ["x", "w2", "w1", "d"])
        let pills = SessionPills.visible(b.sessions, limit: 2)
        #expect(pills.shown.map(\.id) == ["x", "w2"] && pills.more == 2)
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
}
