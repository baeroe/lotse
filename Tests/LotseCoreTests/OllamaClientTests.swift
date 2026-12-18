import Foundation
import Testing
@testable import LotseCore

@Suite(.serialized) struct OllamaClientTests {
    static let streamText = """
        {"model":"m","message":{"role":"assistant","content":"Hal"},"done":false}
        {"model":"m","message":{"role":"assistant","content":"","tool_calls":[{"id":"call_ia6nfkom","function":{"index":0,"name":"open","arguments":{"app":"Mail"}}}]},"done":false}
        {"model":"m","message":{"role":"assistant","content":""},"done":true,"done_reason":"stop","total_duration":8240311542,"load_duration":6280820333,"prompt_eval_count":154,"prompt_eval_cached_count":0,"prompt_eval_duration":1787309334,"eval_count":10,"eval_duration":81008083}

        """
    static let expected: [ChatChunk] = [
        .text("Hal"),
        .toolCall(ToolCall(id: "call_ia6nfkom", name: "open", arguments: .object(["app": .string("Mail")]))),
        .done(ChatStats(promptTokens: 154, cachedPromptTokens: 0, outputTokens: 10, promptMs: 1787, evalMs: 81, loadMs: 6280)),
    ]
    let url = URL(string: "http://127.0.0.1:11434")!

    func client(_ reply: StubURLProtocol.Reply) -> OllamaClient {
        OllamaClient(baseURL: url, session: StubURLProtocol.session(reply))
    }

    func collect(_ client: OllamaClient, _ request: ChatRequest) async throws -> [ChatChunk] {
        var out: [ChatChunk] = []
        for try await chunk in client.chat(request) { out.append(chunk) }
        return out
    }

    let simple = ChatRequest(model: "m", messages: [ChatMessage(role: .user, content: "hi")])

    @Test func encodesRequest() async throws {
        let png = Data([1, 2, 3])
        let call = ToolCall(id: "c1", name: "open", arguments: .object(["app": .string("Safari")]))
        var request = ChatRequest(
            model: "m",
            messages: [
                ChatMessage(role: .user, content: "sieh", images: [png]),
                ChatMessage(role: .assistant, toolCalls: [call]),
                ChatMessage(role: .tool, content: "ok", images: [png], toolName: "open", toolCallID: "c1", isObservation: true),
            ],
            tools: [ToolSpec(name: "open", description: "Öffnet", parameters: .object(["type": .string("object")]))],
            think: .bool(false), keepAlive: "30m"
        )
        _ = try await collect(client(.init(chunks: [Data(Self.streamText.utf8)])), request)
        let body = try #require(StubURLProtocol.sentBody)
        #expect(StubURLProtocol.sentPath == "/api/chat")
        #expect(body["stream"] == .bool(true))
        #expect(body["model"] == .string("m"))
        #expect(body["keep_alive"] == .string("30m"))
        #expect(body["think"] == .bool(false))
        #expect(body["options"] == nil)
        #expect(body["tools"] == .array([.object(["type": .string("function"), "function": .object([
            "name": .string("open"), "description": .string("Öffnet"), "parameters": .object(["type": .string("object")]),
        ])])]))
        let messages = try #require(body["messages"]?.arrayValue)
        #expect(messages[0]["images"] == .array([.string("AQID")]))
        #expect(messages[1]["tool_calls"] == .array([.object(["id": .string("c1"), "function": .object([
            "name": .string("open"), "arguments": .object(["app": .string("Safari")]),
        ])])]))
        #expect(messages[2]["role"] == .string("tool"))
        #expect(messages[2]["tool_name"] == .string("open"))
        #expect(messages[2]["tool_call_id"] == .string("c1"))
        #expect(messages[2]["images"] == .array([.string("AQID")]))
        #expect(messages.allSatisfy { $0["isObservation"] == nil && $0["is_observation"] == nil })

        request.think = .string("low")
        request.options = ["num_ctx": .number(4096)]
        _ = try await collect(client(.init(chunks: [Data(Self.streamText.utf8)])), request)
        let second = try #require(StubURLProtocol.sentBody)
        #expect(second["think"] == .string("low"))
        #expect(second["options"] == .object(["num_ctx": .number(4096)]))
    }

    @Test func readsStream() async throws {
        let chunks = try await collect(client(.init(chunks: [Data(Self.streamText.utf8)])), simple)
        #expect(chunks == Self.expected)
    }

    @Test func readsStreamSplitMidLine() async throws {
        let data = Data(Self.streamText.utf8)
        let cut = data.count / 3
        let chunks = try await collect(client(.init(chunks: [data.prefix(cut), data.dropFirst(cut)])), simple)
        #expect(chunks == Self.expected)
    }

    @Test func thinkingProducesNoChunkAndMissingIDGetsNumber() async throws {
        let text = """
            {"message":{"thinking":"hmm","content":""},"done":false}
            {"message":{"content":"","tool_calls":[{"function":{"name":"a","arguments":{}}},{"function":{"name":"b","arguments":{}}}]},"done":false}
            {"message":{"content":""},"done":true}

            """
        let chunks = try await collect(client(.init(chunks: [Data(text.utf8)])), simple)
        #expect(chunks == [
            .toolCall(ToolCall(id: "call_1", name: "a", arguments: .object([:]))),
            .toolCall(ToolCall(id: "call_2", name: "b", arguments: .object([:]))),
            .done(ChatStats()),
        ])
    }

    @Test func modelMissing() async throws {
        let c = client(.init(status: 404, chunks: [Data(#"{"error":"model 'x' not found"}"#.utf8)]))
        await #expect(throws: LLMError.modelMissing("x")) { try await collect(c, simple) }
    }

    @Test func unreachable() async throws {
        let c = client(.init(error: URLError(.cannotConnectToHost)))
        do {
            _ = try await collect(c, simple)
            Issue.record("kein Fehler")
        } catch let LLMError.unreachable(message) {
            #expect(!message.isEmpty)
        }
    }

    @Test func httpError() async throws {
        let c = client(.init(status: 500, chunks: [Data(#"{"error":"kaputt"}"#.utf8)]))
        await #expect(throws: LLMError.http(500, "kaputt")) { try await collect(c, simple) }
    }

    @Test func listModelsStripsLatest() async throws {
        let json = #"{"models":[{"name":"qwen4-128k:latest"},{"name":"flint:latest"},{"name":"qwen3.5:122b"}]}"#
        let names = try await client(.init(chunks: [Data(json.utf8)])).listModels()
        #expect(names == ["qwen4-128k", "flint", "qwen3.5:122b"])
        #expect(StubURLProtocol.sentPath == "/api/tags")
    }

    @Test func preloadBody() async throws {
        try await client(.init(chunks: [Data(#"{"done":true}"#.utf8)])).preload(model: "m", keepAlive: "30m")
        #expect(StubURLProtocol.sentBody == .object(["model": .string("m"), "messages": .array([]), "keep_alive": .string("30m")]))
    }

    @Test func splitWithoutTrailingNewline() async throws {
        let data = Data(Self.streamText.trimmingCharacters(in: .newlines).utf8)
        let cut = data.count / 2
        let chunks = try await collect(client(.init(chunks: [data.prefix(cut), data.dropFirst(cut)])), simple)
        #expect(chunks == Self.expected)
    }

    @Test func midStreamErrorLineThrows() async throws {
        let text = "{\"message\":{\"content\":\"Hal\"},\"done\":false}\n{\"error\":\"runner crashed\"}\n"
        let c = client(.init(chunks: [Data(text.utf8)]))
        await #expect(throws: LLMError.http(200, "runner crashed")) { try await collect(c, simple) }
    }

    @Test func truncatedStreamThrows() async throws {
        let text = "{\"message\":{\"content\":\"Hal\"},\"done\":false}\n"
        let c = client(.init(chunks: [Data(text.utf8)]))
        await #expect(throws: LLMError.self) { try await collect(c, simple) }
    }

    @Test func midStreamURLErrorIsUnreachable() async throws {
        let text = "{\"message\":{\"content\":\"Hal\"},\"done\":false}\n"
        let c = client(.init(chunks: [Data(text.utf8)], failAfterChunks: URLError(.networkConnectionLost)))
        do {
            _ = try await collect(c, simple)
            Issue.record("kein Fehler")
        } catch LLMError.unreachable {}
    }

    @Test func preloadMidStreamErrorThrows() async throws {
        let c = client(.init(chunks: [Data(#"{"error":"oom"}"#.utf8)]))
        await #expect(throws: LLMError.http(200, "oom")) { try await c.preload(model: "m", keepAlive: "30m") }
    }

    @Test func cancelStopsLoading() async throws {
        let c = client(.init(chunks: [Data(#"{"message":{"content":"Hal"},"done":false}"#.utf8 + [10])], hang: true))
        let request = simple
        let task = Task { () -> [ChatChunk] in try await collect(c, request) }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        _ = try? await task.value
        for _ in 0..<50 where StubURLProtocol.stopCount == 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(StubURLProtocol.stopCount >= 1)
    }
}
