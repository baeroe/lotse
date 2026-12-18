import Foundation
import Testing
@testable import LotseCore

/// Socket in einem kurzen Temp-Ordner (Pfade für Unix-Sockets sind auf 104 Bytes begrenzt), nie in `~/.lotse`.
@Suite(.serialized) struct NoticeSocketTests {
    final class Inbox: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [Notice.Draft] = []
        var drafts: [Notice.Draft] { lock.withLock { items } }
        func add(_ d: Notice.Draft) { lock.withLock { items.append(d) } }
    }

    func folder() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("ln-" + UUID().uuidString.prefix(8), isDirectory: true)
    }

    @Test func deliversOneNoticePerConnection() throws {
        let dir = folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("state/notify.sock")
        let inbox = Inbox()
        let server = NoticeSocketServer(path: path) { inbox.add($0) }
        try server.start()
        defer { server.stop() }
        let draft = Notice.Draft(source: "claude", title: "lotse", text: "fertig", priority: 4, link: "https://example.com")
        #expect(NoticeSocketClient.send(draft, to: path) == .delivered)
        #expect(inbox.drafts == [draft])
        var st = stat()
        #expect(lstat(path.path, &st) == 0 && st.st_mode & 0o777 == 0o600 && (st.st_mode & S_IFMT) == S_IFSOCK)
        #expect(lstat(path.deletingLastPathComponent().path, &st) == 0 && st.st_mode & 0o777 == 0o700)
        server.stop()
        #expect(!FileManager.default.fileExists(atPath: path.path))
        #expect(NoticeSocketClient.send(draft, to: path) == .notRunning)
    }

    @Test func notRunningWithoutSocket() {
        let dir = folder(); defer { try? FileManager.default.removeItem(at: dir) }
        #expect(NoticeSocketClient.send(Notice.Draft(source: "", title: "x", text: ""), to: dir.appendingPathComponent("notify.sock")) == .notRunning)
    }

    @Test func replacesAStaleSocketButNeverAFile() throws {
        let dir = folder(); defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("notify.sock")
        // Verwaister Socket: gebunden, aber niemand hört zu.
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = try #require(NoticeSocketServer.address(path.path))
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        #expect(bound == 0)
        close(fd)
        let server = NoticeSocketServer(path: path) { _ in }
        try server.start()
        #expect(NoticeSocketClient.send(Notice.Draft(source: "", title: "x", text: ""), to: path) == .delivered)
        // Eine zweite Lotse übernimmt einen lebenden Socket nicht.
        #expect(throws: NoticeSocketServer.Failure.alreadyRunning) { try NoticeSocketServer(path: path) { _ in }.start() }
        server.stop()
        // Eine Datei, die kein Socket ist, bleibt liegen.
        try Data("x".utf8).write(to: path)
        #expect(throws: NoticeSocketServer.Failure.notASocket) { try NoticeSocketServer(path: path) { _ in }.start() }
        #expect(try Data(contentsOf: path) == Data("x".utf8))
    }

    @Test func rejectsGarbageAndHugePayloads() throws {
        let dir = folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("notify.sock")
        let inbox = Inbox()
        let server = NoticeSocketServer(path: path) { inbox.add($0) }
        try server.start()
        defer { server.stop() }
        #expect(NoticeSocketClient.exchange(Data("kein json\n".utf8), path: path).hasPrefix(#"{"error":"#))
        #expect(NoticeSocketClient.exchange(Data(#"{"title":5}"#.utf8 + [10]), path: path).hasPrefix(#"{"error":"#))
        let huge = Data(#"{"title":""#.utf8) + Data(repeating: 0x61, count: NoticeSocketServer.maxBytes) + Data(#""}"#.utf8 + [10])
        #expect(NoticeSocketClient.exchange(huge, path: path).hasPrefix(#"{"error":"#))
        #expect(inbox.drafts.isEmpty)
    }

    @Test func pathTooLong() throws {
        let long = URL(fileURLWithPath: "/tmp/" + String(repeating: "x", count: 120) + "/notify.sock")
        #expect(throws: NoticeSocketServer.Failure.pathTooLong) { try NoticeSocketServer(path: long) { _ in }.start() }
    }
}

@Suite struct NotifyCommandTests {
    final class Sent: @unchecked Sendable { var drafts: [Notice.Draft] = [] }

    func run(_ args: [String], result: NoticeSocketClient.Result = .delivered) -> (NotifyCommand.Output, [Notice.Draft]) {
        let sent = Sent()
        let out = NotifyCommand.run(args) { sent.drafts.append($0); return result }
        return (out, sent.drafts)
    }

    @Test func sendsTheNotice() {
        let (out, sent) = run(["--title", "lotse", "--text", "fertig", "--priority", "4", "--source", "claude", "--url", "https://example.com"])
        #expect(out.code == 0 && out.stderr.isEmpty)
        #expect(sent == [Notice.Draft(source: "claude", title: "lotse", text: "fertig", priority: 4, link: "https://example.com")])
        #expect(run(["--text", "nur Text"]).1 == [Notice.Draft(source: "notify", title: "", text: "nur Text")])
    }

    @Test func notRunningIsNoError() {
        let (out, _) = run(["--title", "x"], result: .notRunning)
        #expect(out.code == 0 && out.stderr == "Lotse is not running; the notice was not shown.\n")
    }

    @Test func usageErrors() {
        for args in [[], ["--title"], ["--priority", "9", "--title", "x"], ["--bogus", "x"], ["--title", "x", "--url", "file:///etc/passwd"]] {
            let (out, sent) = run(args)
            #expect(out.code == 2 && out.stderr.contains("Usage: Lotse notify") && sent.isEmpty, "\(args)")
        }
        #expect(run(["--help"]).0.code == 0 && run(["--help"]).0.stdout.contains("Usage: Lotse notify"))
        let (failed, _) = run(["--title", "x"], result: .failed("timeout"))
        #expect(failed.code == 1 && failed.stderr == "Lotse did not take the notice: timeout\n")
    }
}
