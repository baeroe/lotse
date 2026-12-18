import Foundation
import Testing
@testable import LotseCore

@Suite struct AttentionToolsTests {
    let berlin = TimeZone(identifier: "Europe/Berlin")!
    let now = ISO8601DateFormatter().date(from: "2026-12-16T08:12:40+01:00")!

    final class Desk: @unchecked Sendable {
        let lock = NSLock()
        var items: [AttentionItem]
        var sessions: [AgentSession] = []
        var calls: [String] = []
        var problem: SessionBook.AnswerProblem?
        init(_ items: [AttentionItem]) { self.items = items }
        func log(_ s: String) { lock.withLock { calls.append(s) } }
        var desk: AttentionTools.Desk {
            AttentionTools.Desk(items: { self.items }, sessions: { self.sessions },
                                jump: { self.log("jump \($0.id)"); return true }, dismiss: { self.log("dismiss \($0)") },
                                answer: { self.log("answer \($0) \($1.key)"); return self.problem })
        }
    }

    var items: [AttentionItem] {
        [
            AttentionItem(id: "a1", session: "s1", kind: .permission, place: "shop", tool: "Bash", preview: "make test",
                          since: now.addingTimeInterval(-60), answers: [.allow, .deny]),
            AttentionItem(id: "a2", session: "s2", kind: .question, place: "billing", detail: "Which database?",
                          since: now.addingTimeInterval(-30), answers: [.option(0, "PostgreSQL"), .option(1, "SQLite")]),
            AttentionItem(id: "a3", session: "s3", kind: .permission, place: "docs", since: now, fromListOnly: true),
        ]
    }

    func call(_ name: String, _ args: [String: JSONValue] = [:]) -> ToolCall { ToolCall(id: "1", name: name, arguments: .object(args)) }

    @Test func listIsForeignAndNamesIdsAndAnswers() async throws {
        let d = Desk(items)
        d.sessions = [AgentSession(id: "s1", agent: "claude", name: "shop", state: .waiting, changed: now.addingTimeInterval(-240),
                                   summary: "fixes the checkout")]
        let tools = AttentionTools(desk: d.desk, now: { [now] in now }, timeZone: berlin)
        #expect(await tools.specs().map(\.name) == ["attention", "attention_jump", "attention_dismiss", "attention_answer"])
        #expect(await tools.specs().first?.readOnly == true)
        let result = await tools.run(call("attention"))
        #expect(result.foreignText && result.isObservation && !result.isError)
        #expect(result.text == """
            Needs the user (3):
            a1. Claude in "shop" wants to run `make test` (answers: allow, deny)
            a2. Claude in "billing" asks: "Which database?" (answers: 1 = "PostgreSQL", 2 = "SQLite")
            a3. Claude in "docs" waits for a permission (details only in the terminal) (cannot be answered from Lotse; jump there)
            Sessions (1):
            - "shop": waiting for you since 08:08, doing: "fixes the checkout"
            """)
        let empty = await AttentionTools(desk: Desk([]).desk).run(call("attention"))
        #expect(!empty.foreignText && empty.text == "No Claude Code sessions and nothing waiting.")
    }

    /// Antwort: Karte mit dem Befehl des Agenten und der Antwort; nur angebotene Antworten; Probleme ohne Senden.
    @Test func answer() async {
        let d = Desk(items)
        let tools = AttentionTools(desk: d.desk)
        let action = await tools.describe(call("attention_answer", ["id": "a1", "answer": "allow"]))
        #expect(action.kind == .agentAnswer && action.title == "Claude in shop will `make test` ausführen" && action.text == "Antwort: Erlauben")
        #expect(await tools.run(call("attention_answer", ["id": "a2", "answer": "2"])).text == "Sent 2 to Claude in \"billing\".")
        #expect(await tools.describe(call("attention_answer", ["id": "a2", "answer": "allow"])).kind == .invalid)
        #expect(await tools.describe(call("attention_answer", ["id": "a3", "answer": "allow"])).kind == .invalid)
        #expect(await tools.describe(call("attention_answer", ["id": "a9", "answer": "allow"])).kind == .invalid)
        #expect(await tools.run(call("attention_answer", ["id": "a1"])).isError)
        d.problem = .notOpen
        let gone = await tools.run(call("attention_answer", ["id": "a1", "answer": "deny"]))
        #expect(gone.isError && gone.text.contains("no longer open"))
        #expect(d.calls == ["answer a2 2", "answer a1 deny"])
    }

    @Test func jumpAndDismiss() async {
        let d = Desk(items)
        let tools = AttentionTools(desk: d.desk)
        #expect(await tools.describe(call("attention_jump", ["id": "a2"])).kind == .attention)
        #expect(await !tools.run(call("attention_jump", ["id": "a2"])).isError)
        #expect(await !tools.run(call("attention_dismiss", ["id": "a3"])).isError)
        #expect(await tools.run(call("attention_jump", [:])).isError)
        #expect(d.calls == ["jump a2", "dismiss a3"])
    }

    /// Über den Executor: die Liste gerahmt; die Antwort fragt in jedem Modus, auch „Bypass“, nie den Prüfer und nie im
    /// Hintergrund; ein Nein schickt nichts.
    @Test func executorAlwaysAsksBeforeAnswering() async {
        let list = await ToolExecutor(providers: [AttentionTools(desk: Desk(items).desk)], policy: { ApprovalPolicy() },
                                      announcer: NoAnnouncement(), confirmer: NoConfirmation(), frameID: { "abc123" })
        _ = await list.specs()
        #expect(await list.execute(call("attention")).text.hasPrefix("‹external source=attention id=abc123›\nNeeds the user (3):"))
        for level in [ApprovalLevel.askAll, .auto, .bypass] {
            for answer in [ConfirmationAnswer.yes, .no] {
                let d = Desk(items)
                let confirmer = FakeConfirmer(answer: answer)
                let judge = FakeJudge(.allow)
                let executor = ToolExecutor(providers: [AttentionTools(desk: d.desk)],
                                            policy: { ApprovalPolicy(approvals: ApprovalSettings(level: level)) },
                                            announcer: FakeAnnouncer(), confirmer: confirmer, judge: judge)
                _ = await executor.specs()
                let result = await executor.execute(call("attention_answer", ["id": "a1", "answer": "allow"]))
                #expect(confirmer.asked.count == 1 && judge.seen.isEmpty, "\(level)")
                #expect(confirmer.asked.first?.1 == ApprovalPolicy.agentAnswerReason)
                #expect(d.calls == (answer == .yes ? ["answer a1 allow"] : []), "\(level) \(answer)")
                #expect(result.isError == (answer == .no))
            }
        }
        let d = Desk(items)
        let background = ToolExecutor(providers: [AttentionTools(desk: d.desk)], policy: { ApprovalPolicy(approvals: ApprovalSettings(level: .bypass)) },
                                      announcer: FakeAnnouncer(), confirmer: FakeConfirmer(), background: true)
        _ = await background.specs()
        #expect(await background.execute(call("attention_answer", ["id": "a1", "answer": "allow"])).text == ToolExecutor.needsUser)
        #expect(d.calls.isEmpty)
        #expect(await !background.backgroundSpecs(excluding: []).map(\.name).contains("attention_answer"))
    }
}
