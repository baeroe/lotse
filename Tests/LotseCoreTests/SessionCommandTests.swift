import Foundation
import Testing
@testable import LotseCore

@Suite(.serialized) struct SessionCommandTests {
    final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [SessionReport] = []
        var reports: [SessionReport] { lock.withLock { items } }
        func add(_ r: SessionReport) { lock.withLock { items.append(r) } }
    }

    func run(_ args: [String], stdin: String = "", env: [String: String] = [:],
             result: NoticeSocketClient.Result = .delivered) -> (NotifyCommand.Output, [SessionReport]) {
        let sent = Sent()
        let out = SessionCommand.run(args, stdin: { Data(stdin.utf8) }, environment: env) { sent.add($0); return result }
        return (out, sent.reports)
    }

    @Test func readsTheHookInput() {
        let input = #"{"session_id":"abc-123","cwd":"/Users/x/shop","hook_event_name":"Stop","transcript_path":"/t"}"#
        let (out, sent) = run(["--agent", "claude", "--state", "done", "--pid", "4242", "--hook-input"], stdin: input,
                              env: ["HERDR_ENV": "1", "HERDR_PANE_ID": "w1:p3"])
        #expect(out == NotifyCommand.Output())
        #expect(sent == [SessionReport(agent: "claude", state: .done, id: "abc-123", folder: "/Users/x/shop", pid: 4242, pane: "w1:p3")])
    }

    @Test func idFromPidAndExplicitValuesWin() {
        let (_, a) = run(["--agent", "pi", "--state", "working", "--pid", "77"])
        #expect(a.first?.id == "pid-77" && a.first?.pane == nil)
        let (_, b) = run(["--agent", "codex", "--state", "idle", "--id", "mine", "--cwd", "/a", "--hook-input"],
                         stdin: #"{"session_id":"other","cwd":"/b"}"#)
        #expect(b.first?.id == "mine" && b.first?.folder == "/a")
        // Ohne HERDR_ENV=1 kein Pane.
        let (_, c) = run(["--agent", "pi", "--state", "working", "--pid", "77"], env: ["HERDR_PANE_ID": "w1:p1"])
        #expect(c.first?.pane == nil)
    }

    @Test func rejectsBadInput() {
        #expect(run(["--agent", "Claude!", "--state", "done", "--id", "x"]).0.code == 2)
        #expect(run(["--agent", "claude", "--state", "sleeping", "--id", "x"]).0.code == 2)
        #expect(run(["--agent", "claude", "--state", "done"]).0.code == 2)  // weder id noch pid
        #expect(run(["--agent", "claude", "--state", "done", "--id", "a b"]).0.code == 2)
        #expect(run(["--agent", "claude", "--state", "done", "--pid", "-3"]).0.code == 2)
        #expect(run(["--agent", "claude", "--state", "done", "--id", "x", "--bogus", "1"]).0.code == 2)
        #expect(run(["--agent", "claude", "--state", "done", "--id", "x", "--name", String(repeating: "n", count: 201)]).0.code == 2)
        // Kaputtes Hook-JSON: ohne pid kein id → Fehler, aber nie gesendet.
        let (out, sent) = run(["--agent", "claude", "--state", "done", "--hook-input"], stdin: "kaputt")
        #expect(out.code == 2 && sent.isEmpty)
    }

    @Test func neverFailsAHookWhenLotseIsAway() {
        let (a, _) = run(["--agent", "claude", "--state", "done", "--id", "x"], result: .notRunning)
        #expect(a.code == 0 && a.stdout.isEmpty && !a.stderr.isEmpty)
        let (b, _) = run(["--agent", "claude", "--state", "done", "--id", "x"], result: .failed("agent sessions are turned off in Lotse"))
        #expect(b.code == 0 && b.stdout.isEmpty)
    }

    @Test func socketParsesSessionLines() {
        let r = SessionReport(agent: "claude", state: .waiting, id: "abc", name: "lotse", folder: "/x", pid: 12, pane: "w1:p1")
        #expect(NoticeSocketServer.message(r.line.dropLast()) == .success(.session(r)))
        func problem(_ s: String) -> String? {
            if case .failure(let p) = NoticeSocketServer.message(Data(s.utf8)) { return p.text }
            return nil
        }
        #expect(problem(#"{"session":{"agent":"claude","state":"done","id":"x","extra":1}}"#) == "unknown field extra")
        #expect(problem(#"{"session":{"agent":"claude","state":"done","id":"x"},"title":"t"}"#) == "session must be the only field")
        #expect(problem(#"{"session":{"agent":"claude","state":"done"}}"#) != nil)
        #expect(problem(#"{"session":{"agent":"claude","state":"done","pid":3.5}}"#) == "pid must be a process id")
        #expect(NoticeSocketServer.message(Data(#"{"session":{"agent":"pi","state":"ended","pid":9}}"#.utf8))
                == .success(.session(SessionReport(agent: "pi", state: .ended, id: "pid-9", pid: 9))))
    }
}

/// Im Suite der Socket-Tests (seriell): `NoticeSocketServer.start` setzt kurz die umask des Prozesses, parallel angelegte Ordner
/// bekämen sonst falsche Rechte.
extension NoticeSocketTests {
    @Test func sessionsOverTheSocket() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("ls-" + UUID().uuidString.prefix(8))
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("notify.sock")
        let sent = SessionCommandTests.Sent()
        let server = NoticeSocketServer(path: path, onNotice: nil, onSession: { sent.add($0) })
        try server.start()
        defer { server.stop() }
        let r = SessionReport(agent: "codex", state: .working, id: "t1", folder: "/x")
        #expect(NoticeSocketClient.send(r, to: path) == .delivered)
        #expect(sent.reports == [r])
        // Meldungen sind hier abgeschaltet.
        #expect(NoticeSocketClient.send(Notice.Draft(source: "x", title: "t", text: ""), to: path) == .failed("notices are turned off in Lotse"))
    }
}
