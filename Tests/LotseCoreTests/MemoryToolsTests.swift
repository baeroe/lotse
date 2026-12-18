import Foundation
import Testing
@testable import LotseCore

/// Werkzeug `remember` (Gedächtnis/Verlauf-Design, Abschnitt 1): eine Zeile ins Gedächtnis, nach Rückfrage „Gedächtnis“.
struct MemoryToolsTests {
    func call(_ args: JSONValue) -> ToolCall { ToolCall(id: "m", name: "remember", arguments: args) }

    @Test func specAndDescribe() async throws {
        let tools = MemoryTools(store: MemoryStore(fileURL: nil))
        let spec = try #require(await tools.specs().first)
        #expect(spec.name == "remember")
        #expect(spec.parameters["required"] == .array([.string("text")]))
        let a = await tools.describe(call(.object(["text": .string("  Mag\nDunkelmodus ")])))
        #expect(a.kind == .remember && a.summary == "Merke „Mag Dunkelmodus“" && a.text == "Mag Dunkelmodus")
        let long = await tools.describe(call(.object(["text": .string(String(repeating: "x", count: 60))])))
        #expect(long.summary == "Merke „\(String(repeating: "x", count: 40))…“")
        for bad: JSONValue in [.object([:]), .object(["text": .string(" \n")]), .object(["text": .number(3)]), .null] {
            #expect(await tools.describe(call(bad)).kind == .invalid, "\(bad)")
        }
    }

    @Test func runStoresOnce() async {
        let store = MemoryStore(fileURL: nil)
        let tools = MemoryTools(store: store)
        let r = await tools.run(call(.object(["text": .string("Mag Dunkelmodus")])))
        #expect(r == .ok("Remembered."))
        #expect(await tools.run(call(.object(["text": .string("Mag Dunkelmodus")]))) == .ok("Already remembered."))
        #expect(await store.entries == ["Mag Dunkelmodus"])
    }

    @Test func confirmationShowsTheTextAndNoStoresNothing() async {
        let store = MemoryStore(fileURL: nil)
        let confirmer = FakeConfirmer(answer: .no)
        let executor = ToolExecutor(providers: [MemoryTools(store: store)], policy: { ApprovalPolicy() },
                                    announcer: FakeAnnouncer(), confirmer: confirmer)
        let r = await executor.execute(call(.object(["text": .string("Mag Dunkelmodus")])))
        #expect(r.isError)
        #expect(confirmer.asked.map(\.0.text) == ["Mag Dunkelmodus"])
        #expect(confirmer.asked.map(\.1) == ["Etwas dauerhaft merken"])
        #expect(await store.entries.isEmpty)
        confirmer.answer = .yes
        #expect(await executor.execute(call(.object(["text": .string("Mag Dunkelmodus")]))) == .ok("Remembered."))
        #expect(await store.entries == ["Mag Dunkelmodus"])
        #expect(await executor.tainted == false)  // merken liest nichts Fremdes
    }
}
