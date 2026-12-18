import Foundation
import Testing
@testable import LotseCore

struct TraceLogTests {
    func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("lotse-trace-\(UUID().uuidString)")
    }
    func lines(_ dir: URL) throws -> [[String: Any]] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return try files.sorted().flatMap { f in
            try String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8)
                .split(separator: "\n").map { try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
        }
    }
    static let noon = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func writesLlmAndToolLines() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let log = TraceLog(directory: dir, enabled: true, now: { Self.noon })
        await log.llm(model: "m", stats: ChatStats(promptTokens: 1, cachedPromptTokens: 2, outputTokens: 3, promptMs: 4, evalMs: 5, loadMs: 6), toolCalls: ["open"])
        await log.tool(ToolCall(id: "1", name: "open", arguments: .object([:])), result: .error("x"), ms: 12)
        let l = try lines(dir)
        #expect(l.count == 2)
        let t = try #require(l[0]["t"] as? String)
        #expect(t.range(of: #"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$"#, options: .regularExpression) != nil)
        #expect(l[0]["kind"] as? String == "llm")
        #expect(l[0]["model"] as? String == "m" && l[0]["provider"] as? String == "ollama")
        #expect(l[0]["cacheWriteTokens"] == nil)
        #expect(l[0]["promptTokens"] as? Int == 1 && l[0]["cachedPromptTokens"] as? Int == 2)
        #expect(l[0]["outputTokens"] as? Int == 3 && l[0]["promptMs"] as? Int == 4)
        #expect(l[0]["evalMs"] as? Int == 5 && l[0]["loadMs"] as? Int == 6)
        #expect(l[0]["toolCalls"] as? [String] == ["open"])
        #expect(l[1]["kind"] as? String == "tool")
        #expect(l[1]["name"] as? String == "open" && l[1]["ms"] as? Int == 12)
        #expect(l[1]["ok"] as? Bool == false && l[1]["result"] as? String == "x")
        let name = try #require(FileManager.default.contentsOfDirectory(atPath: dir.path).first)
        #expect(name.range(of: #"^trace-\d{4}-\d\d-\d\d\.jsonl$"#, options: .regularExpression) != nil)
    }

    @Test func writesFirstWordLine() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let log = TraceLog(directory: dir, enabled: true, now: { Self.noon })
        await log.firstWord(ms: 812)
        let l = try lines(dir)
        #expect(l.count == 1)
        #expect(l[0]["kind"] as? String == "firstWord" && l[0]["ms"] as? Int == 812)
    }

    @Test func switchableWithoutRestart() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let off = TraceLog(directory: dir, enabled: false)
        func t(_ n: String) -> ToolCall { ToolCall(id: n, name: n, arguments: .object([:])) }
        await off.tool(t("a"), result: .ok(""), ms: 1)
        #expect(!FileManager.default.fileExists(atPath: dir.path))
        await off.setEnabled(true)
        await off.tool(t("b"), result: .ok(""), ms: 1)
        await off.setEnabled(false)
        await off.tool(t("c"), result: .ok(""), ms: 1)
        #expect(try lines(dir).map { $0["name"] as? String } == ["b"])
    }

    @Test func toolLineHasArgumentsAndFullResult() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let log = TraceLog(directory: dir, enabled: true)
        let call = ToolCall(id: "1", name: "tracker_list_items", arguments: .object(["limit": .number(20), "page": .number(2)]))
        let long = String(repeating: "x", count: 9000)
        await log.tool(call, result: .ok(long, images: [Data([1]), Data([2])]), ms: 3)
        let l = try lines(dir)[0]
        #expect(l["arguments"] as? [String: Int] == ["limit": 20, "page": 2])
        #expect((l["result"] as? String)?.count == 9000)
        #expect(l["images"] as? Int == 2)
        #expect(l["summary"] == nil && l["point"] == nil && l["app"] == nil)
    }

    @Test func conversationLines() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let log = TraceLog(directory: dir, enabled: true)
        await log.turnStarted()
        await log.user(text: "Öffne TeamSpeak", context: "[Kontext: App „Mail“]")
        await log.user(text: "ja", via: "⌥↩")
        await log.assistant(text: "Mache ich.", toolCalls: [
            ToolCall(id: "a", name: "open", arguments: .object(["app": .string("TeamSpeak")])),
            ToolCall(id: "b", name: "remember", arguments: .object(["text": .string("Mag TeamSpeak")])),
        ])
        await log.approval(summary: "Merke „Mag TeamSpeak“", reason: "Etwas dauerhaft merken", answer: "other", said: "lieber nicht")
        await log.approval(summary: "Öffne App „TeamSpeak“", answer: "ok")
        await log.turnEnded(reason: "maxSteps", steps: 25)
        let l = try lines(dir)
        #expect(l.map { $0["kind"] as? String } == ["turn", "user", "user", "assistant", "approval", "approval", "turn"])
        #expect(l[0]["event"] as? String == "start")
        #expect(l[1]["text"] as? String == "Öffne TeamSpeak" && l[1]["context"] as? String == "[Kontext: App „Mail“]" && l[1]["via"] == nil)
        #expect(l[2]["text"] as? String == "ja" && l[2]["via"] as? String == "⌥↩" && l[2]["context"] == nil)
        #expect(l[3]["text"] as? String == "Mache ich.")
        let calls = try #require(l[3]["toolCalls"] as? [[String: Any]])
        #expect(calls.map { $0["name"] as? String } == ["open", "remember"])
        #expect(calls[0]["arguments"] as? [String: String] == ["app": "TeamSpeak"])
        #expect(calls[1]["arguments"] as? [String: String] == ["text": "Mag TeamSpeak"])
        #expect(l[4]["asked"] as? Bool == true && l[4]["reason"] as? String == "Etwas dauerhaft merken")
        #expect(l[4]["answer"] as? String == "other" && l[4]["said"] as? String == "lieber nicht")
        #expect(l[5]["asked"] as? Bool == false && l[5]["answer"] as? String == "ok" && l[5]["summary"] as? String == "Öffne App „TeamSpeak“")
        #expect(l[6]["event"] as? String == "end" && l[6]["reason"] as? String == "maxSteps" && l[6]["steps"] as? Int == 25)
    }

    @Test func redactsSecretsInEveryText() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let log = TraceLog(directory: dir, enabled: true)
        await log.setRedactions(["s3cret-token"])
        await log.user(text: "nimm s3cret-token")
        await log.tool(ToolCall(id: "1", name: "a_t", arguments: .object(["k": .array([.string("x s3cret-token")])])),
                       result: .ok("token=s3cret-token"), ms: 1)
        let raw = try String(contentsOf: try #require(FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first), encoding: .utf8)
        #expect(!raw.contains("s3cret"))
        let l = try lines(dir)
        #expect(l[0]["text"] as? String == "nimm ***" && l[1]["result"] as? String == "token=***")
        #expect(l[1]["arguments"] as? [String: [String]] == ["k": ["x ***"]])
    }

    @Test func pruneDeletesOldFilesOnly() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        func name(_ daysAgo: Int) -> String {
            "trace-\(f.string(from: Calendar.current.date(byAdding: .day, value: -daysAgo, to: Self.noon)!)).jsonl"
        }
        for d in [0, 1, 7, 8, 30] { try Data().write(to: dir.appendingPathComponent(name(d))) }
        try Data().write(to: dir.appendingPathComponent("notes.txt"))
        await TraceLog(directory: dir, enabled: true, now: { Self.noon }).prune()
        let left = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        #expect(left == [name(0), name(1), name(7), "notes.txt"])
    }

    @Test func fileIsPrivate() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let log = TraceLog(directory: dir, enabled: true, now: { Self.noon })
        await log.firstWord(ms: 1)
        let file = try #require(try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first)
        let perms = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(perms == 0o600)
    }

    final class Clock: @unchecked Sendable {
        private let lock = NSLock(); private var d = TraceLogTests.noon
        var date: Date { get { lock.withLock { d } } set { lock.withLock { d = newValue } } }
    }

    @Test func newDayPrunes() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let clock = Clock()
        let log = TraceLog(directory: dir, enabled: true, now: { clock.date })
        await log.firstWord(ms: 1)
        clock.date = Calendar.current.date(byAdding: .day, value: 10, to: Self.noon)!
        await log.firstWord(ms: 2)
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(left.count == 1)
        #expect(try lines(dir).map { $0["ms"] as? Int } == [2])
    }

    @Test func linesCarryIncreasingSeqAndApprovalKeepsGivenSeq() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let log = TraceLog(directory: dir, enabled: true)
        let early = TraceLog.nextSeq()
        await log.turnStarted()
        await log.user(text: "a")
        await log.approval(summary: "s", reason: "r", answer: "yes", seq: early)
        let seqs = try lines(dir).map { $0["seq"] as? Int }
        #expect(seqs[0]! < seqs[1]! && seqs[2] == early && early < seqs[0]!)
    }
}
