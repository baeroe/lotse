import Foundation
import Testing
@testable import LotseCore

struct PromptWarmUpTests {
    /// Zwei Anfragen, gleicher Systemprompt, gleiche Werkzeuge und Stufe, verschiedener Nutzertext ab dem ersten Zeichen:
    /// erst die zweite legt in Ollamas MLX-Runner einen Cache-Stand direkt hinter Systemprompt und Werkzeugen an.
    @Test func sendsTwoRequestsThatDivergeRightAfterThePrefix() async throws {
        let llm = FakeLLM([.chunks([.done(ChatStats())])])
        let tools = [ToolSpec(name: "open", description: "d", parameters: .object([:]))]
        try await PromptWarmUp.run(llm, model: "m", system: "S", tools: tools, think: .string("low"), keepAlive: "30m")
        let r = llm.requests
        #expect(r.count == 2)
        for q in r {
            #expect(q.model == "m")
            #expect(q.messages.count == 2)
            #expect(q.messages[0] == ChatMessage(role: .system, content: "S"))
            #expect(q.tools == tools)
            #expect(q.think == .string("low"))
            #expect(q.keepAlive == "30m")
            #expect(q.options == ["num_predict": .number(1)])
        }
        let a = r[0].messages[1].content, b = r[1].messages[1].content
        #expect(a.first != b.first)
    }

    /// Abgebrochen während der ersten Anfrage: keine zweite.
    @Test func stopsWhenCancelled() async {
        let llm = FakeLLM([.chunks([.done(ChatStats())])])
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await PromptWarmUp.run(llm, model: "m", system: "S", tools: [], think: .bool(false), keepAlive: "30m")
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(llm.requests.isEmpty)
    }

    @Test func errorsArePassedOn() async {
        let llm = FakeLLM([.fail(LLMError.unreachable("weg"))])
        await #expect(throws: LLMError.unreachable("weg")) {
            try await PromptWarmUp.run(llm, model: "m", system: "S", tools: [], think: .bool(false), keepAlive: "30m")
        }
    }
}
