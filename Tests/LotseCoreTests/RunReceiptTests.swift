import Foundation
import Testing
@testable import LotseCore

/// Beleg je Lauf im Messprotokoll (Zeile `receipt`): Auslöser, Modell, Stufe, schreibende Aufrufe mit Freigabe und Beleg, Ende.
struct RunReceiptTests {
    func call(_ name: String = "t", _ args: JSONValue = .object(["secret": .string("p4ssw0rd")])) -> ToolCall {
        ToolCall(id: "1", name: name, arguments: args)
    }

    func executor(_ action: @escaping @Sendable (ToolCall) -> ActionDescription, answer: ConfirmationAnswer = .yes,
                  level: ApprovalLevel = .askAll, readOnly: Set<String> = [], background: Bool = false, judge: (any ActionJudging)? = nil,
                  result: @escaping @Sendable (ToolCall) -> ToolResult = { _ in .ok(#"{"id": "SHOP-12", "url": "https://tracker.example/SHOP-12?x=1"}"#) }) -> ToolExecutor {
        var approvals = ApprovalSettings()
        approvals.level = level
        let provider = FakeProvider(names: ["t", "r"], readOnly: readOnly, action: action, result: result)
        return ToolExecutor(providers: [provider], policy: { [approvals] in ApprovalPolicy(approvals: approvals) },
                            announcer: FakeAnnouncer(), confirmer: FakeConfirmer(answer: answer), background: background, judge: judge)
    }

    static let mcp: @Sendable (ToolCall) -> ActionDescription = { _ in ActionDescription(kind: .mcp, summary: "MCP tracker: create") }

    @Test func evidenceIsAnAddressOrAnId() {
        #expect(RunReceipt.evidence(in: #"{"ok":true,"url":"https://tracker.example/SHOP-12"}"#) == "https://tracker.example/SHOP-12")
        #expect(RunReceipt.evidence(in: #"{"data":{"id":"4711","title":"x"}}"#) == "4711")
        #expect(RunReceipt.evidence(in: #"{"key": "SHOP-12"}"#) == "SHOP-12")
        #expect(RunReceipt.evidence(in: "Watch 'Water' every 20 min until 23:00 (reminder). First at 08:32. Id: w1.") == "w1")
        #expect(RunReceipt.evidence(in: "Created SHOP-12 for you") == "SHOP-12")
        #expect(RunReceipt.evidence(in: #"{"ok":true}"#) == nil)
        #expect(RunReceipt.evidence(in: "Opened in the browser.") == nil)
        #expect(RunReceipt.evidence(in: "https://example.com/" + String(repeating: "a", count: 200))?.count == 81)
    }

    @Test func eachWriteSaysHowItWasAuthorized() async {
        let yes = executor(Self.mcp)
        await yes.beginTurn(userText: "x")
        _ = await yes.execute(call())
        #expect(await yes.receiptWrites == [.init(tool: "t", authorization: .yes, ok: true, evidence: "https://tracker.example/SHOP-12?x=1")])

        let always = executor(Self.mcp, answer: .yesAlways)
        _ = await always.execute(call())
        #expect(await always.receiptWrites.map(\.authorization) == [.yesAlways])

        let no = executor(Self.mcp, answer: .no)
        _ = await no.execute(call())
        #expect(await no.receiptWrites == [.init(tool: "t", authorization: .declined, ok: false)])

        let other = executor(Self.mcp, answer: .other("nimm den anderen"))
        _ = await other.execute(call())
        #expect(await other.receiptWrites.map(\.authorization) == [.declined])

        // „Bypass“ hätte in „Auto“ den Prüfer gebraucht; früheres „Ja, immer“ braucht keine Frage.
        let quiet = executor(Self.mcp, level: .bypass)
        _ = await quiet.execute(call())
        #expect(await quiet.receiptWrites.map(\.authorization) == [.bypass])
        let auto = executor { _ in ActionDescription(kind: .mcp, summary: "MCP", mcpAutoApproved: true) }
        _ = await auto.execute(call())
        #expect(await auto.receiptWrites.map(\.authorization) == [.autoApproved])

        let announced = executor({ _ in ActionDescription(kind: .openApp, summary: "Öffne") }, level: .bypass)
        _ = await announced.execute(call())
        #expect(await announced.receiptWrites.map(\.authorization) == [.announced])

        let failed = executor(Self.mcp, result: { _ in .error("boom") })
        _ = await failed.execute(call())
        #expect(await failed.receiptWrites == [.init(tool: "t", authorization: .yes, ok: false)])

        let invalid = executor { _ in ActionDescription(kind: .invalid, summary: "bad") }
        _ = await invalid.execute(call())
        #expect(await invalid.receiptWrites == [.init(tool: "t", authorization: .invalid, ok: false)])
    }

    /// „Auto“: der Beleg nennt die Entscheidung des Prüfers; erlaubt heißt `judged`, sonst entscheidet der Nutzer.
    @Test func judgeDecisionIsInTheReceipt() async {
        let allowed = executor(Self.mcp, level: .auto, judge: FakeJudge(.allow))
        await allowed.beginTurn(userText: "leg das Ticket an")
        _ = await allowed.execute(call())
        #expect(await allowed.receiptWrites == [.init(tool: "t", authorization: .judged, ok: true,
                                                     evidence: "https://tracker.example/SHOP-12?x=1", judge: "allow")])
        let asked = executor(Self.mcp, answer: .no, level: .auto, judge: FakeJudge(.ask))
        _ = await asked.execute(call())
        #expect(await asked.receiptWrites == [.init(tool: "t", authorization: .declined, ok: false, judge: "ask")])
    }

    @Test func readingCallsAreNotListedAndTurnsStartEmpty() async {
        let e = executor({ _ in ActionDescription(kind: .look, summary: "Lese") }, readOnly: ["r"])
        _ = await e.execute(call("r"))
        #expect(await e.receiptWrites.isEmpty)
        _ = await e.execute(call("t"))
        #expect(await e.receiptWrites.count == 1)
        await e.beginTurn(userText: "neu")
        #expect(await e.receiptWrites.isEmpty)
    }

    @Test func backgroundRefusesWhatWouldAsk() async {
        let e = executor(Self.mcp, background: true)
        _ = await e.execute(call())
        #expect(await e.receiptWrites == [.init(tool: "t", authorization: .refused, ok: false)])
    }

    /// Ein Zug schreibt am Ende genau eine Zeile `receipt`: ohne Argumente (keine Geheimnisse), mit Beleg aus dem Ergebnis.
    @Test func turnWritesOneReceiptLine() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-receipt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let trace = TraceLog(directory: dir, enabled: true)
        let llm = FakeLLM([.chunks([.toolCall(call()), .done(ChatStats())]), .chunks([.text("Angelegt."), .done(ChatStats())])])
        var s = Settings()
        s.language = "de"
        s.think = "low"
        let settings = s
        let agent = AgentLoop(llm: llm, executor: executor(Self.mcp), settings: { settings }, trace: trace)
        for await _ in agent.run(userText: "Leg ein Ticket an", context: .none) {}
        let text = try String(contentsOf: try #require(FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first),
                              encoding: .utf8)
        let receipts = text.split(separator: "\n").filter { $0.contains(#""kind":"receipt""#) }
        #expect(receipts.count == 1)
        let line = try #require(receipts.first)
        #expect(!line.contains("p4ssw0rd") && !line.contains("x=1"))
        let r = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(r["trigger"] as? String == "talk" && r["key"] as? String == "⌥ rechts")
        #expect(r["provider"] as? String == "ollama" && r["model"] as? String == Settings.defaultMainModel && r["think"] as? String == "low")
        #expect(r["level"] as? String == "ask" && r["end"] as? String == "done")  // Modus aus der Regel des Executors
        let writes = try #require(r["writes"] as? [[String: Any]])
        #expect(writes.count == 1 && writes[0]["tool"] as? String == "t" && writes[0]["auth"] as? String == "yes" && writes[0]["ok"] as? Bool == true)
        #expect(writes[0]["evidence"] as? String == "https://tracker.example/SHOP-12?***")  // Query maskiert wie überall im Protokoll
    }

    @Test func watchCheckWritesAReceipt() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-receipt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let trace = TraceLog(directory: dir, enabled: true)
        let llm = FakeLLM([.chunks([.toolCall(ToolCall(id: "r", name: WatchCheckRunner.reportTool, arguments: .object(["found": .bool(false)]))),
                                    .done(ChatStats())])])
        let runner = WatchCheckRunner(llm: llm, executor: executor(Self.mcp, background: true), settings: { Settings() },
                                      prompt: { "SYSTEM" }, trace: trace)
        let w = Watch(id: "w3", kind: .until, title: "Mail Ada", check: "check mail", message: nil, interval: 5, start: Date(),
                      end: Date().addingTimeInterval(3600), maxCount: nil, foreign: false)
        _ = await runner.run(w)
        let entries = try String(contentsOf: try #require(FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first),
                                 encoding: .utf8).split(separator: "\n").compactMap { TraceReader.entry(from: Data($0.utf8), decoder: JSONDecoder()) }
        guard case .receipt(let r)? = entries.last?.event else { Issue.record("kein Beleg"); return }
        #expect(r.trigger == "watch" && r.watchID == "w3" && r.title == "Mail Ada" && r.end == "notFound" && r.writes.isEmpty)
    }

    @Test func formatIsOneLocalizedLine() {
        let r = TraceReceipt(trigger: "talk", key: "⌥ rechts", provider: "ollama", model: "qwen4-128k", think: "low", level: "normal",
                             writes: [.init(tool: "tracker_create", auth: "yes", ok: true, evidence: "SHOP-12"),
                                      .init(tool: "open", auth: "declined", ok: false)], end: "done")
        #expect(TraceFormat.receipt(r)
            == "Beleg: Sprechtaste ⌥ rechts · Ollama qwen4-128k, Nachdenken Niedrig · Modus „Auto“ · tracker_create (Ja) ✓ SHOP-12, open (abgelehnt) ✗ · Ende: fertig")
        let judged = TraceReceipt(trigger: "talk", provider: "ollama", model: "q", think: "low", level: "auto",
                                  writes: [.init(tool: "t", auth: "judged", ok: true, judge: "allow"),
                                           .init(tool: "v", auth: "yes", ok: true, judge: "ask"),
                                           .init(tool: "u", auth: "bypass", ok: true)], end: "done")
        #expect(TraceFormat.receipt(judged).contains("t (Prüfer erlaubt) ✓, v (Ja, Prüfer: nachfragen) ✓, u (Modus „Bypass“) ✓"))
        let w = TraceReceipt(trigger: "watch", watchID: "w1", title: "Wasser\nNeu", provider: "anthropic", model: "m", think: "false",
                             level: "noQuestions", writes: [], end: "found")
        #expect(TraceFormat.receipt(w).hasPrefix("Beleg: Wache „Wasser⏎ Neu“ (w1) · Anthropic m, Nachdenken Aus · Modus „Bypass“"))
        #expect(TraceFormat.receipt(w).hasSuffix("keine Schreibzugriffe · Ende: Treffer"))
        let line = TraceFormat.lines([TraceEntry(seq: 5, time: nil, event: .receipt(r))]).first
        #expect(line?.style == .receipt && line?.text == TraceFormat.receipt(r))
    }
}
