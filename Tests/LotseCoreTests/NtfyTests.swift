import Foundation
import Testing
@testable import LotseCore

@Suite struct NtfyTests {
    final class Inbox: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [Notice.Draft] = []
        var drafts: [Notice.Draft] { lock.withLock { items } }
        func add(_ d: Notice.Draft) { lock.withLock { items.append(d) } }
    }

    @Test func urls() {
        #expect(NtfyFeed.url(server: "https://ntfy.example.com/", topic: "lotse_1", since: nil)?.absoluteString == "https://ntfy.example.com/lotse_1/json")
        #expect(NtfyFeed.url(server: "http://192.168.1.2:8080", topic: "x", since: "abc")?.absoluteString == "http://192.168.1.2:8080/x/json?since=abc")
        #expect(NtfyFeed.url(server: "http://ntfy.example.com", topic: "x", since: nil) == nil)  // http nur im eigenen Netz
        #expect(NtfyFeed.url(server: "https://u:p@ntfy.example.com", topic: "x", since: nil) == nil)
        #expect(NtfyFeed.url(server: "https://ntfy.example.com", topic: "../admin", since: nil) == nil)
        #expect(NtfyFeed.url(server: "https://ntfy.example.com", topic: "", since: nil) == nil)
        #expect(NtfyFeed.target(server: "https://ntfy.example.com/", topic: "lotse") == "https://ntfy.example.com/lotse")
    }

    @Test func parsesOnlyMessages() {
        let msg = #"{"id":"sPs71M8A2T","time":1700000000,"event":"message","topic":"lotse","title":"Backup","message":"fertig","priority":5,"tags":["x"],"click":"https://example.com/b"}"#
        let parsed = NtfyFeed.parse(Data(msg.utf8), topic: "lotse")
        #expect(parsed?.id == "sPs71M8A2T")
        #expect(parsed?.draft == Notice.Draft(source: "ntfy", title: "Backup", text: "fertig", priority: 5, link: "https://example.com/b"))
        #expect(NtfyFeed.parse(Data(#"{"id":"a","event":"keepalive","topic":"lotse"}"#.utf8), topic: "lotse") == nil)
        #expect(NtfyFeed.parse(Data(#"{"id":"b","event":"message","message":"ohne Titel"}"#.utf8), topic: "lotse")?.draft.title == "lotse")
    }

    @Test func streamsAndCatchesUpWithSince() async throws {
        let body = [#"{"id":"o1","event":"open","topic":"lotse"}"#,
                    #"{"id":"m1","event":"message","topic":"lotse","message":"eins"}"#,
                    #"{"id":"k1","event":"keepalive","topic":"lotse"}"#,
                    #"{"id":"m2","event":"message","topic":"lotse","title":"Zwei","message":"zwei","priority":4}"#].joined(separator: "\n") + "\n"
        let server = try LocalHTTPServer { r in
            r.path.contains("since=") ? LocalHTTPServer.Response(body: Data(), delay: .seconds(5)) : LocalHTTPServer.Response(body: Data(body.utf8))
        }
        let inbox = Inbox()
        let feed = NtfyFeed(server: server.base, topic: "lotse", token: { "tk_geheim" }, deliver: { inbox.add($0) },
                            sleep: { _ in try? await Task.sleep(for: .milliseconds(20)) })
        let task = Task { await feed.run() }
        for _ in 0..<100 where server.requests.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        task.cancel()
        #expect(inbox.drafts.map(\.text) == ["eins", "zwei"])
        #expect(inbox.drafts.last?.priority == 4)
        let requests = server.requests
        #expect(requests.first?.path == "/lotse/json")
        #expect(requests.first?.headers["authorization"] == "Bearer tk_geheim")  // 127.0.0.1: eigenes Netz
        #expect(requests.count >= 2 && requests[1].path == "/lotse/json?since=m2")
    }

    @Test func noRedirectAndErrorsRetry() async throws {
        let server = try LocalHTTPServer(LocalHTTPServer.Response(status: 302, headers: ["Location": "http://127.0.0.1:1/x"]))
        let inbox = Inbox()
        let feed = NtfyFeed(server: server.base, topic: "lotse", token: { nil }, deliver: { inbox.add($0) },
                            sleep: { _ in try? await Task.sleep(for: .milliseconds(20)) })
        let task = Task { await feed.run() }
        for _ in 0..<100 where server.requests.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        task.cancel()
        #expect(inbox.drafts.isEmpty)
        #expect(server.requests.allSatisfy { $0.path.hasPrefix("/lotse/json") && $0.headers["authorization"] == nil })
    }
}
