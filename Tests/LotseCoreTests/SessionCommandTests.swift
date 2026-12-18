import Foundation
import Testing
@testable import LotseCore

@Suite struct SessionCommandTests {
    /// Alte Hooks rufen noch `Lotse session …`: nichts passiert, Exit 0, nichts auf stdout.
    @Test func oldCommandIsSilent() {
        let out = SessionCommand.run(["--agent", "claude", "--state", "done", "--hook-input"])
        #expect(out.code == 0 && out.stdout.isEmpty && out.stderr.contains("Lotse hooks install claude"))
    }
}

/// Im Suite der Socket-Tests (seriell): `NoticeSocketServer.start` setzt kurz die umask des Prozesses, parallel angelegte Ordner
/// bekämen sonst falsche Rechte.
extension NoticeSocketTests {
    @Test func claudeEventsOverTheSocket() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("ls-" + UUID().uuidString.prefix(8))
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("notify.sock")
        let got = Box<[ClaudeHookEvent]>([])
        let held = Box<ClaudeResponder?>(nil)
        let server = NoticeSocketServer(path: path, onNotice: nil, onClaude: { e, r in
            got.mutate { $0.append(e) }
            if let r { held.mutate { $0 = r } }
        })
        try server.start()
        defer { server.stop() }
        // Ohne Halten: sofort ok.
        let stop = ClaudeHookEvent(event: .stop, sessionID: "s1", cwd: "/x", message: "fertig")
        #expect(NoticeSocketClient.request(stop.line, path: path, timeout: 2) == #"{"ok":true}"#)
        #expect(got.value == [stop])
        // Gehalten: die Antwort kommt später über den Responder.
        let ask = ClaudeHookEvent(event: .permissionRequest, sessionID: "s1", toolName: "Bash", preview: "rm -rf build", hold: true)
        let answer = Box<String?>(nil)
        let client = Thread { let a = NoticeSocketClient.request(ask.line, path: path, timeout: 5); answer.mutate { $0 = a } }
        client.start()
        for _ in 0..<100 where held.value == nil { Thread.sleep(forTimeInterval: 0.02) }
        let responder = try #require(held.value)
        #expect(responder.isOpen)
        #expect(responder.reply(ClaudeHookReply.permission(allow: true)))
        for _ in 0..<100 where answer.value == nil { Thread.sleep(forTimeInterval: 0.02) }
        #expect(answer.value == ClaudeHookReply.permission(allow: true))
        #expect(!responder.reply("{}"))  // nur einmal
        // Meldungen sind hier abgeschaltet.
        #expect(NoticeSocketClient.send(Notice.Draft(source: "x", title: "t", text: ""), to: path) == .failed("notices are turned off in Lotse"))
    }

    /// Geht der Hook, bevor jemand antwortet (Claude Code hat ihn beendet), meldet der Responder das einmal.
    @Test func responderNoticesWhenTheHookGoes() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("ls-" + UUID().uuidString.prefix(8))
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("notify.sock")
        let held = Box<ClaudeResponder?>(nil)
        let server = NoticeSocketServer(path: path, onNotice: nil, onClaude: { _, r in if let r { held.mutate { $0 = r } } })
        try server.start()
        defer { server.stop() }
        let ask = ClaudeHookEvent(event: .permissionRequest, sessionID: "s1", toolName: "Bash", hold: true)
        // Kurzes Zeitlimit beim Lesen: der Client gibt nach 1 s auf und schließt.
        let client = Thread { _ = NoticeSocketClient.request(ask.line, path: path, timeout: 1) }
        client.start()
        for _ in 0..<100 where held.value == nil { Thread.sleep(forTimeInterval: 0.02) }
        let responder = try #require(held.value)
        let gone = Box(0)
        responder.watch(on: DispatchQueue(label: "test")) { gone.mutate { $0 += 1 } }
        for _ in 0..<150 where gone.value == 0 { Thread.sleep(forTimeInterval: 0.02) }
        #expect(gone.value == 1 && !responder.isOpen)
        #expect(!responder.reply("{}"))
    }

    @Test func socketParsesClaudeLines() {
        let e = ClaudeHookEvent(event: .permissionRequest, sessionID: "abc", cwd: "/x", toolName: "AskUserQuestion",
                                questions: [.init(question: "Welche?", header: "Obst", options: ["Apfel", "Birne"])],
                                toolInput: .object(["questions": .array([])]), hold: true,
                                location: SessionLocation(pid: 12, tty: "/dev/ttys004", tmuxSocket: "/tmp/tmux-501/default", tmuxPane: "%3"))
        #expect(NoticeSocketServer.message(e.line.dropLast()) == .success(.claude(e)))
        func problem(_ s: String) -> String? {
            if case .failure(let p) = NoticeSocketServer.message(Data(s.utf8)) { return p.text }
            return nil
        }
        #expect(problem(#"{"claude":{"event":"Stop","session_id":"x","extra":1}}"#) == "unknown field extra")
        #expect(problem(#"{"claude":{"event":"Stop","session_id":"x"},"title":"t"}"#) == "claude must be the only field")
        #expect(problem(#"{"claude":{"event":"Notification","session_id":"x"}}"#) == "unknown event")
        #expect(problem(#"{"claude":{"event":"Stop","session_id":"a b"}}"#) == "session_id is invalid")
        #expect(problem(#"{"claude":{"event":"Stop","session_id":"x","location":{"tty":"/dev/../etc"}}}"#) == "location is invalid")
        // Halten nur bei PermissionRequest der Hauptsitzung.
        guard case .success(.claude(let sub)) = NoticeSocketServer.message(Data(#"{"claude":{"event":"PermissionRequest","session_id":"x","agent_id":"a1","hold":true}}"#.utf8)),
              case .success(.claude(let stop)) = NoticeSocketServer.message(Data(#"{"claude":{"event":"Stop","session_id":"x","hold":true}}"#.utf8)) else {
            Issue.record("nicht gelesen"); return
        }
        #expect(!sub.hold && !stop.hold)
    }
}
