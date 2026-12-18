import Foundation
import Testing
@testable import LotseCore

@Suite struct HerdrTests {
    static let list = #"{"id":"lotse","result":{"type":"agent_list","agents":[{"terminal_id":"t1","agent":"claude","terminal_title":"✳ lotse Meldungen","terminal_title_stripped":"lotse Meldungen","agent_status":"working","workspace_id":"w1","tab_id":"w1:t1","pane_id":"w1:p1","focused":false,"revision":1,"cwd":"/Users/x/lotse"},{"terminal_id":"t2","agent":"codex","agent_status":"idle","workspace_id":"w1","tab_id":"w1:t2","pane_id":"w1:p2","focused":false,"revision":0,"cwd":"/Users/x/shop"}]}}"#

    static func status(_ pane: String, _ status: String) -> String {
        #"{"data":{"agent":"claude","agent_status":""# + status + #"","pane_id":""# + pane + #"","workspace_id":"w1"},"event":"pane.agent_status_changed"}"#
    }

    final class Inbox: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [SessionChange] = []
        var changes: [SessionChange] { lock.withLock { items } }
        func add(_ c: SessionChange) { lock.withLock { items.append(c) } }
        func drafts(_ o: SessionChange.Options) -> [Notice.Draft] { changes.compactMap { $0.notice(o) } }
    }

    @Test func listsAgentsWithNames() throws {
        let herdr = try FakeHerdr { _ in [Self.list] }
        defer { herdr.stop() }
        let agents = try HerdrSocket(path: herdr.path).listAgents()
        #expect(agents == [HerdrAgent(paneID: "w1:p1", agent: "claude", name: "lotse Meldungen", status: "working", folder: "/Users/x/lotse"),
                           HerdrAgent(paneID: "w1:p2", agent: "codex", name: "shop", status: "idle", folder: "/Users/x/shop")])
        #expect(herdr.requests == [.object(["id": .string("lotse"), "method": .string("agent.list"), "params": .object([:])])])
    }

    @Test func parsesEvents() {
        #expect(HerdrSocket.event(Data(Self.status("w1:p1", "blocked").utf8)) == .status(paneID: "w1:p1", agent: "claude", status: "blocked"))
        #expect(HerdrSocket.event(Data(#"{"data":{"pane_id":"w2:p79","type":"pane_closed","workspace_id":"w2"},"event":"pane_closed"}"#.utf8)) == .changed)
        #expect(HerdrSocket.event(Data(#"{"data":{"agent":"claude","final_status":"idle","pane_id":"w2:p2P","released":true,"type":"pane_agent_detected"},"event":"pane_agent_detected"}"#.utf8)) == .changed)
        #expect(HerdrSocket.event(Data("kaputt".utf8)) == .other)
    }

    @Test func blockedAndDoneBecomeNotices() async throws {
        let herdr = try FakeHerdr { request in
            switch request["method"]?.stringValue {
            case "agent.list": [Self.list]
            case "events.subscribe": [#"{"id":"lotse-sub","result":{"type":"subscription_started"}}"#, "<wait>",
                                      Self.status("w1:p1", "working"), Self.status("w1:p1", "blocked"), Self.status("w1:p1", "done"),
                                      Self.status("w1:p2", "done"), Self.status("w1:p1", "idle"), "<hold>"]
            default: []
            }
        }
        defer { herdr.stop() }
        let inbox = Inbox()
        let book = SessionBook()
        let feed = HerdrFeed(socket: HerdrSocket(path: herdr.path), book: book, onChange: { inbox.add($0) },
                             sleep: { _ in try? await Task.sleep(for: .milliseconds(50)) })
        let task = Task { await feed.run() }
        // Das Abo bleibt offen (`<hold>`), bis alles geprüft ist: der Stand hängt nicht davon ab, wie schnell dieser Test drankommt.
        for _ in 0..<100 where !inbox.drafts(.init()).contains(where: { $0.source == "codex" }) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(book.sessions.contains { $0.id == "herdr:w1:p1" && $0.name == "lotse Meldungen" && $0.folder == "/Users/x/lotse" })
        task.cancel()
        herdr.release()
        let options = SessionChange.Options(waiting: true, done: false)
        #expect(inbox.drafts(options).first == Notice.Draft(source: "claude", title: "lotse Meldungen", text: "wartet auf dich", priority: 4))
        #expect(!inbox.drafts(options).contains { $0.text == "ist fertig" })  // „fertig“ abgeschaltet
        #expect(inbox.drafts(.init()).contains(Notice.Draft(source: "codex", title: "shop", text: "ist fertig", priority: 3)))
        let subscribe = try #require(herdr.requests.first { $0["method"]?.stringValue == "events.subscribe" })
        let types = subscribe["params"]?["subscriptions"]?.arrayValue?.map { "\($0["type"]?.stringValue ?? "")/\($0["pane_id"]?.stringValue ?? "")" }
        #expect(types == ["pane.agent_status_changed/w1:p1", "pane.agent_status_changed/w1:p2", "pane.agent_detected/", "pane.created/", "pane.closed/"])
        // Nach dem Ende des Feeds sind die herdr-Sitzungen weg.
        for _ in 0..<50 where !book.sessions.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(book.sessions.isEmpty)
    }

    @Test func focusesAPane() throws {
        let herdr = try FakeHerdr { _ in [#"{"id":"lotse","result":{"type":"ok"}}"#] }
        defer { herdr.stop() }
        try HerdrSocket(path: herdr.path).focus(pane: "w1:p2")
        #expect(herdr.requests == [.object(["id": .string("lotse"), "method": .string("pane.focus"), "params": .object(["pane_id": .string("w1:p2")])])])
    }

    @Test func missingSocketIsQuiet() {
        let none = HerdrSocket(path: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fehlt-\(UUID().uuidString.prefix(6)).sock"))
        #expect(throws: HerdrSocket.Failure.missing) { try none.listAgents() }
    }

    @Test func defaultPath() {
        #expect(HerdrSocket.defaultPath(environment: ["HERDR_SOCKET_PATH": "/x/h.sock"]).path == "/x/h.sock")
        #expect(HerdrSocket.defaultPath(environment: [:]).path.hasSuffix("/.config/herdr/herdr.sock"))
    }
}
