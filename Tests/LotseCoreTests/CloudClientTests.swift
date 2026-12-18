import Foundation
import Testing
@testable import LotseCore

/// Cloud-Clients nur gegen `CloudStub` (nie echte Server, nie echte Schlüssel). Eine serialisierte Suite, weil der Stub
/// globalen Zustand hat.
@Suite(.serialized) struct CloudClientTests {
    static let key = "sk-test-SECRET-0123456789"
    static let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2]) // base64 iVBORwEC
    static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0])

    static let tools = [
        ToolSpec(name: "screenshot", description: "Takes a screenshot", parameters: .object(["type": .string("object")]), readOnly: true),
        ToolSpec(name: "open", description: "Opens", parameters: try! JSONValue.parse(Data(#"{"type":"object","properties":{"app":{"type":"string"}}}"#.utf8))),
    ]

    func json(_ s: String) -> JSONValue { try! JSONValue.parse(Data(s.utf8)) }

    func collect(_ client: any LLMClient, _ request: ChatRequest) async throws -> [ChatChunk] {
        var out: [ChatChunk] = []
        for try await c in client.chat(request) { out.append(c) }
        return out
    }

    func cloudError(_ client: any LLMClient, _ request: ChatRequest) async -> LLMError? {
        do { _ = try await collect(client, request); return nil } catch { return error as? LLMError }
    }

    /// Ein Zug mit Werkzeug: System, Nutzer, Antwort mit Denkblock und Aufruf, Ergebnis mit Bild.
    func turn(model: String, think: JSONValue, assistantData: JSONValue) -> ChatRequest {
        ChatRequest(model: model, messages: [
            ChatMessage(role: .system, content: "SYS"),
            ChatMessage(role: .user, content: "Mach einen Screenshot"),
            ChatMessage(role: .assistant, toolCalls: [ToolCall(id: "toolu_1", name: "screenshot", arguments: .object([:]))],
                        providerData: assistantData),
            ChatMessage(role: .tool, content: "Screenshot taken.", images: [Self.png], toolName: "screenshot", toolCallID: "toolu_1",
                        isObservation: true),
        ], tools: Self.tools, think: think)
    }

    // MARK: - Anthropic

    static let anthropicThinking = #"[{"type":"thinking","thinking":"","signature":"sig1"},{"type":"tool_use","id":"toolu_1","name":"screenshot","input":{}}]"#

    @Test func anthropicGoldenBody() async throws {
        let request = turn(model: "claude-sonnet-5-5", think: .string("low"), assistantData: json(Self.anthropicThinking))
        let expected = json("""
        {"model":"claude-sonnet-5-5","max_tokens":16000,
         "system":[{"type":"text","text":"SYS","cache_control":{"type":"ephemeral"}}],
         "tools":[{"name":"screenshot","description":"Takes a screenshot","input_schema":{"type":"object"}},
                  {"name":"open","description":"Opens","input_schema":{"type":"object","properties":{"app":{"type":"string"}}},"cache_control":{"type":"ephemeral"}}],
         "messages":[
          {"role":"user","content":[{"type":"text","text":"Mach einen Screenshot"}]},
          {"role":"assistant","content":\(Self.anthropicThinking)},
          {"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_1","content":[{"type":"text","text":"Screenshot taken."},
            {"type":"image","source":{"type":"base64","media_type":"image/png","data":"iVBORwEC"}}],"cache_control":{"type":"ephemeral"}}]}],
         "output_config":{"effort":"low"},
         "fallbacks":"default"}
        """)
        #expect(AnthropicClient.body(for: request) == expected)
        // Über HTTP: Pfad, Header, derselbe Body.
        let reply = #"{"stop_reason":"end_turn","content":[{"type":"text","text":"ok"}],"usage":{"input_tokens":1,"output_tokens":1}}"#
        let client = AnthropicClient(key: Self.key, session: CloudStub.session(json: reply))
        _ = try await collect(client, request)
        #expect(CloudStub.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(CloudStub.headers["x-api-key"] == Self.key)
        #expect(CloudStub.headers["anthropic-version"] == "2026-10-21")
        #expect(CloudStub.headers["anthropic-beta"] == "server-side-fallback-2026-07-01")
        #expect(CloudStub.body == expected)
    }

    /// Haltepunkte: letztes Werkzeug, System, letzter Block der letzten Nutzernachricht; höchstens vier.
    @Test func anthropicCacheControlPlacement() throws {
        let request = ChatRequest(model: "claude-haiku-5-5", messages: [
            ChatMessage(role: .system, content: "SYS"),
            ChatMessage(role: .user, content: "alt"), ChatMessage(role: .assistant, content: "Antwort"),
            ChatMessage(role: .user, content: "neu", images: [Self.jpeg]),
        ], tools: Self.tools, think: .string("low"))
        let body = AnthropicClient.body(for: request)
        let encoded = String(decoding: try body.encoded(), as: UTF8.self)
        #expect(encoded.components(separatedBy: "cache_control").count - 1 == 3)
        #expect(body["tools"]?.arrayValue?[0]["cache_control"] == nil)
        #expect(body["tools"]?.arrayValue?[1]["cache_control"] == AnthropicClient.ephemeral)
        let messages = try #require(body["messages"]?.arrayValue)
        #expect(messages[0]["content"]?.arrayValue?[0]["cache_control"] == nil)
        let last = try #require(messages[2]["content"]?.arrayValue)
        #expect(last[0]["cache_control"] == nil && last[1]["type"] == .string("image") && last[1]["cache_control"] == AnthropicClient.ephemeral)
        #expect(last[1]["source"]?["media_type"] == .string("image/jpeg"))
        // Haiku: kein Ersatzmodell, kein Beta-Header.
        #expect(body["fallbacks"] == nil)
        #expect(AnthropicClient.headers(model: "claude-haiku-5-5", key: "k")["anthropic-beta"] == nil)
        #expect(AnthropicClient.headers(model: "claude-opus-5-5", key: "k")["anthropic-beta"] == "server-side-fallback-2026-07-01")
        #expect(AnthropicClient.headers(model: "claude-fable-5-2", key: "k")["anthropic-beta"] == "server-side-fallback-2026-07-01")
    }

    @Test func anthropicEffortMapping() {
        func map(_ m: String, _ t: JSONValue) -> (JSONValue?, String) { AnthropicClient.effort(for: m, think: t) }
        let between: JSONValue = .object(["type": .string("between_tools")]), disabled: JSONValue = .object(["type": .string("disabled")])
        #expect(map("claude-sonnet-5-5", .bool(false)) == (between, "low"))
        #expect(map("claude-haiku-5-5", .bool(false)) == (disabled, "low"))
        #expect(map("claude-opus-5-5", .bool(false)) == (nil, "low"))
        #expect(map("claude-fable-5-2", .bool(false)) == (nil, "low"))
        for m in ["claude-haiku-5-5", "claude-sonnet-5-5", "claude-opus-5-5", "claude-fable-5-2"] {
            #expect(map(m, .string("low")) == (nil, "low"))
            #expect(map(m, .string("medium")) == (nil, "medium"))
            #expect(map(m, .string("high")) == (nil, "high"))
            #expect(map(m, .bool(true)) == (nil, "medium"))
            #expect(map(m, .string("xhigh")) == (nil, "xhigh"))
        }
        // Kein `budget_tokens`, kein `tool_choice`, keine Sampling-Parameter.
        let body = AnthropicClient.body(for: ChatRequest(model: "claude-sonnet-5-5", messages: [ChatMessage(role: .user, content: "x")],
                                                         think: .bool(false), options: ["seed": .number(1), "num_predict": .number(1)]))
        #expect(body["thinking"] == between && body["output_config"] == .object(["effort": .string("low")]))
        for k in ["tool_choice", "temperature", "seed", "options", "stream"] { #expect(body[k] == nil) }
    }

    @Test func anthropicParsesToolUseThinkingAndUsage() throws {
        let reply = json("""
        {"model":"claude-haiku-5-5","stop_reason":"tool_use","content":[
          {"type":"thinking","thinking":"","signature":"s"},{"type":"text","text":"Ich schaue."},
          {"type":"tool_use","id":"toolu_9","name":"open","input":{"app":"Mail"}}],
         "usage":{"input_tokens":100,"cache_creation_input_tokens":2000,"cache_read_input_tokens":14000,"output_tokens":42}}
        """)
        let chunks = try AnthropicClient.parse(reply, ms: 900)
        #expect(chunks == [
            .text("Ich schaue."),
            .toolCall(ToolCall(id: "toolu_9", name: "open", arguments: .object(["app": .string("Mail")]))),
            .providerData(reply["content"]!),
            .done(ChatStats(promptTokens: 16_100, cachedPromptTokens: 14_000, outputTokens: 42, evalMs: 900, cacheWriteTokens: 2000)),
        ])
    }

    /// Denkblöcke (auch ein `fallback`-Block) gehen im nächsten Schritt unverändert zurück.
    @Test func anthropicThinkingBlocksRoundTrip() throws {
        let content = json(#"[{"type":"fallback","from":{"model":"claude-sonnet-5-5"},"to":{"model":"claude-sonnet-5"}},{"type":"thinking","thinking":"Plan","signature":"abc=="},{"type":"tool_use","id":"t1","name":"open","input":{"app":"Notes"}}]"#)
        let chunks = try AnthropicClient.parse(.object(["stop_reason": .string("tool_use"), "content": content]), ms: 1)
        guard case .providerData(let data)? = chunks.first(where: { if case .providerData = $0 { true } else { false } }) else {
            Issue.record("keine providerData"); return
        }
        let next = ChatRequest(model: "claude-sonnet-5-5", messages: [
            ChatMessage(role: .user, content: "Öffne Notizen"),
            ChatMessage(role: .assistant, toolCalls: [ToolCall(id: "t1", name: "open", arguments: .object(["app": .string("Notes")]))], providerData: data),
            ChatMessage(role: .tool, content: "Opened.", toolName: "open", toolCallID: "t1"),
        ], think: .string("low"))
        #expect(AnthropicClient.body(for: next)["messages"]?.arrayValue?[1]["content"] == content)
    }

    @Test func anthropicStopReasons() {
        #expect(throws: LLMError.cloud(.anthropic, .refused)) {
            try AnthropicClient.parse(self.json(#"{"stop_reason":"refusal","content":[],"stop_details":{"category":"cyber"}}"#), ms: 1)
        }
        #expect(throws: LLMError.cloud(.anthropic, .truncated)) {
            try AnthropicClient.parse(self.json(#"{"stop_reason":"max_tokens","content":[{"type":"text","text":"Hal"}]}"#), ms: 1)
        }
    }

    @Test func httpErrorsMapToCloudFailures() async {
        let request = ChatRequest(model: "claude-haiku-5-5", messages: [ChatMessage(role: .user, content: "x")])
        let cases: [(Int, String, CloudFailure)] = [
            (401, #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key \#(Self.key)"}}"#, .unauthorized(401)),
            (429, #"{"type":"error","error":{"type":"rate_limit_error","message":"slow down"}}"#, .rateLimited),
            (529, #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#, .overloaded),
            (404, #"{"type":"error","error":{"type":"not_found_error","message":"model"}}"#, .unknownModel("claude-haiku-5-5")),
            (400, #"{"type":"error","error":{"type":"invalid_request_error","message":"bad \#(Self.key) here"}}"#, .http(400, "bad *** here")),
        ]
        for (status, body, failure) in cases {
            let client = AnthropicClient(key: Self.key, session: CloudStub.session(json: body, status: status), retry: .none)
            let error = await cloudError(client, request)
            #expect(error == .cloud(.anthropic, failure), "HTTP \(status)")
            #expect(!"\(String(describing: error))".contains(Self.key))
            #expect(!AgentLoop.message(for: error as Any as! Error).contains(Self.key))
        }
        let offline = AnthropicClient(key: Self.key, session: CloudStub.session(CloudStub.Reply(error: URLError(.notConnectedToInternet))))
        if case .cloud(.anthropic, .unreachable)? = await cloudError(offline, request) {} else { Issue.record("offline nicht erkannt") }
    }

    @Test func cloudRequiresHTTPS() async {
        let session = CloudStub.session(json: "{}")
        let client = AnthropicClient(key: Self.key, baseURL: URL(string: "http://api.anthropic.com/v1/")!, session: session)
        #expect(await cloudError(client, ChatRequest(model: "m", messages: [])) == .cloud(.anthropic, .insecure))
        #expect(CloudStub.count == 0)
    }

    @Test func userFacingMessagesNameProvider() {
        #expect(AgentLoop.message(for: LLMError.cloud(.anthropic, .missingKey))
            == "Kein API-Schlüssel für Anthropic. Lege ihn in den Einstellungen unter „Allgemein“ an.")
        #expect(AgentLoop.message(for: LLMError.cloud(.google, .overloaded)) == "Google ist gerade überlastet. Versuch es gleich noch einmal.")
        #expect(AgentLoop.message(for: LLMError.cloud(.openai, .http(500, "x"))) == "OpenAI meldet einen Fehler (HTTP 500).")
        #expect(AgentLoop.message(for: LLMError.cloud(.anthropic, .refused)) == "Anthropic hat die Anfrage abgelehnt.")
    }

    // MARK: - OpenAI-kompatibel

    static let geminiCalls = #"[{"id":"call_1","type":"function","function":{"name":"screenshot","arguments":"{}"},"extra_content":{"google":{"thought_signature":"abc"}}}]"#

    @Test func googleGoldenBody() async throws {
        let request = turn(model: "gemini-4-hydrogen", think: .bool(false), assistantData: json(#"{"tool_calls":\#(Self.geminiCalls)}"#))
        let expected = json("""
        {"model":"gemini-4-hydrogen","reasoning_effort":"minimal",
         "tools":[{"type":"function","function":{"name":"screenshot","description":"Takes a screenshot","parameters":{"type":"object"}}},
                  {"type":"function","function":{"name":"open","description":"Opens","parameters":{"type":"object","properties":{"app":{"type":"string"}}}}}],
         "messages":[
          {"role":"system","content":"SYS"},
          {"role":"user","content":"Mach einen Screenshot"},
          {"role":"assistant","content":null,"tool_calls":\(Self.geminiCalls)},
          {"role":"tool","tool_call_id":"toolu_1","content":"Screenshot taken.","name":"screenshot"},
          {"role":"user","content":[{"type":"text","text":"Image returned by the tool call screenshot above."},
            {"type":"image_url","image_url":{"url":"data:image/png;base64,iVBORwEC"}}]}]}
        """)
        #expect(OpenAICompatibleClient.body(for: request, provider: .google) == expected)
        let reply = #"{"choices":[{"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":5,"completion_tokens":1,"total_tokens":6}}"#
        let client = OpenAICompatibleClient(config: .google, key: Self.key, session: CloudStub.session(json: reply))
        _ = try await collect(client, request)
        #expect(CloudStub.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")
        #expect(CloudStub.headers["Authorization"] == "Bearer \(Self.key)")
        #expect(CloudStub.body == expected)
    }

    @Test func googleEffort() {
        #expect(OpenAICompatibleClient.reasoningEffort(think: .bool(false)) == "minimal")
        #expect(OpenAICompatibleClient.reasoningEffort(think: .string("low")) == "low")
        #expect(OpenAICompatibleClient.reasoningEffort(think: .bool(true)) == "medium")
    }

    /// Mehrere Werkzeug-Ergebnisse mit Bild: erst alle Tool-Nachrichten, dann eine Nutzernachricht mit den Bildern.
    @Test func imagesFollowAllToolMessagesOfAStep() throws {
        let messages = OpenAICompatibleClient.messages([
            ChatMessage(role: .assistant, toolCalls: [ToolCall(id: "a", name: "screenshot", arguments: .object([:])),
                                                      ToolCall(id: "b", name: "open", arguments: .object([:]))]),
            ChatMessage(role: .tool, content: "Shot.", images: [Self.jpeg], toolName: "screenshot", toolCallID: "a"),
            ChatMessage(role: .tool, content: "Opened.", toolName: "open", toolCallID: "b"),
        ], provider: .google)
        #expect(messages.map { $0["role"]?.stringValue } == ["assistant", "tool", "tool", "user"])
        #expect(messages[3]["content"]?.arrayValue?[1]["image_url"]?["url"]?.stringValue?.hasPrefix("data:image/jpeg;base64,") == true)
    }

    @Test func openAIParsesToolCallsAndUsage() throws {
        let reply = json("""
        {"choices":[{"message":{"role":"assistant","content":null,"tool_calls":[
           {"id":"call_7","type":"function","function":{"name":"open","arguments":"{\\"app\\":\\"Mail\\"}"},"extra_content":{"google":{"thought_signature":"x"}}},
           {"type":"function","function":{"name":"screenshot","arguments":""}}]},"finish_reason":"tool_calls"}],
         "usage":{"prompt_tokens":16000,"completion_tokens":20,"total_tokens":16100,"prompt_tokens_details":{"cached_tokens":15000}}}
        """)
        let chunks = try OpenAICompatibleClient.parse(reply, provider: .google, ms: 700)
        let raw = json(#"[{"id":"call_7","type":"function","function":{"name":"open","arguments":"{\"app\":\"Mail\"}"},"extra_content":{"google":{"thought_signature":"x"}}},{"id":"call_2","type":"function","function":{"name":"screenshot","arguments":""}}]"#)
        #expect(chunks == [
            .toolCall(ToolCall(id: "call_7", name: "open", arguments: .object(["app": .string("Mail")]))),
            .toolCall(ToolCall(id: "call_2", name: "screenshot", arguments: .object([:]))),
            .providerData(.object(["tool_calls": raw])),
            .done(ChatStats(promptTokens: 16_000, cachedPromptTokens: 15_000, outputTokens: 100, evalMs: 700)),
        ])
    }

    @Test func compatibleRefusalAndLength() {
        #expect(throws: LLMError.cloud(.google, .refused)) {
            try OpenAICompatibleClient.parse(self.json(#"{"choices":[{"message":{"content":null,"refusal":"no"},"finish_reason":"stop"}]}"#), provider: .google, ms: 1)
        }
        #expect(throws: LLMError.cloud(.google, .refused)) {
            try OpenAICompatibleClient.parse(self.json(#"{"choices":[{"message":{"content":""},"finish_reason":"content_filter"}]}"#), provider: .google, ms: 1)
        }
        #expect(throws: LLMError.cloud(.google, .truncated)) {
            try OpenAICompatibleClient.parse(self.json(#"{"choices":[{"message":{"content":"Hal"},"finish_reason":"length"}]}"#), provider: .google, ms: 1)
        }
    }

    /// Gemini liefert Fehler als Array.
    @Test func geminiErrors() async {
        let request = ChatRequest(model: "gemini-4-hydrogen", messages: [ChatMessage(role: .user, content: "x")])
        let gemini = OpenAICompatibleClient(config: .google, key: Self.key, session: CloudStub.session(
            json: #"[{"error":{"code":400,"message":"key \#(Self.key) bad","status":"INVALID_ARGUMENT"}}]"#, status: 400))
        #expect(await cloudError(gemini, request) == .cloud(.google, .http(400, "key *** bad")))
        let busy = OpenAICompatibleClient(config: .google, key: Self.key, session: CloudStub.session(json: "{}", status: 503), retry: .none)
        #expect(await cloudError(busy, request) == .cloud(.google, .overloaded))
        let badKey = OpenAICompatibleClient(config: .google, key: Self.key, session: CloudStub.session(
            json: #"[{"error":{"code":400,"message":"API key not valid.","status":"INVALID_ARGUMENT","details":[{"reason":"API_KEY_INVALID"}]}}]"#,
            status: 400))
        #expect(await cloudError(badKey, request) == .cloud(.google, .unauthorized(400)))
    }

    // MARK: - OpenAI (Responses API)

    /// Rohe `output`-Elemente einer Antwort mit Nachdenken und Werkzeugaufruf (wie `providerData` sie hält).
    static let responsesOutput = #"[{"id":"rs_1","type":"reasoning","summary":[],"encrypted_content":"ENC1"},{"id":"fc_1","type":"function_call","status":"completed","call_id":"call_1","name":"screenshot","arguments":"{}"}]"#

    @Test func responsesGoldenBody() async throws {
        let request = turn(model: "gpt-6.2-sol", think: .string("low"), assistantData: json(Self.responsesOutput))
        let expected = json("""
        {"model":"gpt-6.2-sol","instructions":"SYS","store":false,"include":["reasoning.encrypted_content"],
         "reasoning":{"effort":"low"},
         "tools":[{"type":"function","name":"screenshot","description":"Takes a screenshot","parameters":{"type":"object"},"strict":false},
                  {"type":"function","name":"open","description":"Opens","parameters":{"type":"object","properties":{"app":{"type":"string"}}},"strict":false}],
         "input":[
          {"role":"user","content":"Mach einen Screenshot"},
          \(Self.responsesOutput.dropFirst().dropLast()),
          {"type":"function_call_output","call_id":"toolu_1","output":[{"type":"input_text","text":"Screenshot taken."},
            {"type":"input_image","image_url":"data:image/png;base64,iVBORwEC"}]}]}
        """)
        #expect(OpenAIResponsesClient.body(for: request) == expected)
        let reply = #"{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],"usage":{"input_tokens":5,"output_tokens":1}}"#
        let client = OpenAIResponsesClient(key: Self.key, session: CloudStub.session(json: reply))
        #expect(try await collect(client, request).first == .text("ok"))
        #expect(CloudStub.url?.absoluteString == "https://api.openai.com/v1/responses")
        #expect(CloudStub.headers["Authorization"] == "Bearer \(Self.key)")
        #expect(CloudStub.body == expected)
    }

    /// Ohne rohe Form (Verlauf früherer Züge): Text als Assistenten-Nachricht, Aufrufe als `function_call`; Nutzerbild als
    /// `input_image` in der Nutzernachricht.
    @Test func responsesInputWithoutProviderData() {
        let input = OpenAIResponsesClient.input([
            ChatMessage(role: .user, content: "Was ist das?", images: [Self.jpeg]),
            ChatMessage(role: .assistant, content: "Moment.", toolCalls: [ToolCall(id: "c9", name: "open", arguments: .object(["app": .string("Mail")]))]),
            ChatMessage(role: .tool, content: "", toolName: "open", toolCallID: "c9"),
        ])
        #expect(input == [
            json(#"{"role":"user","content":[{"type":"input_text","text":"Was ist das?"},{"type":"input_image","image_url":"data:image/jpeg;base64,/9j/4A=="}]}"#),
            json(#"{"role":"assistant","content":"Moment."}"#),
            json(#"{"type":"function_call","call_id":"c9","name":"open","arguments":"{\"app\":\"Mail\"}"}"#),
            json(#"{"type":"function_call_output","call_id":"c9","output":"(empty)"}"#),
        ])
    }

    @Test func responsesEffort() {
        func effort(_ m: String, _ t: JSONValue) -> String { OpenAIResponsesClient.reasoningEffort(model: m, think: t) }
        #expect(effort("gpt-6.2-sol", .bool(false)) == "low")
        #expect(effort("gpt-6.3-astra", .bool(false)) == "low")
        #expect(effort("gpt-6.1-terra", .bool(false)) == "none")
        #expect(effort("gpt-6.1-terra", .string("low")) == "low")
        #expect(effort("gpt-6-luna", .string("high")) == "none")
        #expect(effort("gpt-6.2-sol", .string("medium")) == "medium")
        #expect(effort("gpt-6.2-sol", .bool(true)) == "medium")
        #expect(effort("gpt-6.2-sol", .string("high")) == "high")
        #expect(effort("gpt-6.3-astra", .string("xhigh")) == "xhigh")
    }

    @Test func responsesParsesOutputAndUsage() throws {
        let reply = json("""
        {"status":"completed","output":[
          {"id":"rs_1","type":"reasoning","summary":[],"encrypted_content":"ENC"},
          {"id":"msg_1","type":"message","role":"assistant","phase":"commentary","content":[{"type":"output_text","text":"Ich schaue nach."}]},
          {"id":"fc_1","type":"function_call","call_id":"call_7","name":"open","arguments":"{\\"app\\":\\"Mail\\"}"},
          {"id":"fc_2","type":"function_call","name":"screenshot","arguments":""}],
         "usage":{"input_tokens":16000,"input_tokens_details":{"cached_tokens":14000,"cache_write_tokens":1500},
                  "output_tokens":120,"output_tokens_details":{"reasoning_tokens":100},"total_tokens":16120}}
        """)
        let chunks = try OpenAIResponsesClient.parse(reply, ms: 700)
        var raw = try #require(reply["output"]?.arrayValue)
        raw[3] = json(#"{"id":"fc_2","type":"function_call","name":"screenshot","arguments":"","call_id":"call_4"}"#)
        #expect(chunks == [
            .text("Ich schaue nach."),
            .toolCall(ToolCall(id: "call_7", name: "open", arguments: .object(["app": .string("Mail")]))),
            .toolCall(ToolCall(id: "call_4", name: "screenshot", arguments: .object([:]))),
            .providerData(.array(raw)),
            .done(ChatStats(promptTokens: 16_000, cachedPromptTokens: 14_000, outputTokens: 120, evalMs: 700, cacheWriteTokens: 1_500)),
        ])
    }

    @Test func responsesRefusalIncompleteFailed() {
        #expect(throws: LLMError.cloud(.openai, .refused)) {
            try OpenAIResponsesClient.parse(self.json(#"{"status":"completed","output":[{"type":"message","content":[{"type":"refusal","refusal":"no"}]}]}"#), ms: 1)
        }
        #expect(throws: LLMError.cloud(.openai, .truncated)) {
            try OpenAIResponsesClient.parse(self.json(#"{"status":"incomplete","incomplete_details":{"reason":"max_output_tokens"},"output":[]}"#), ms: 1)
        }
        #expect(throws: LLMError.cloud(.openai, .refused)) {
            try OpenAIResponsesClient.parse(self.json(#"{"status":"incomplete","incomplete_details":{"reason":"content_filter"},"output":[]}"#), ms: 1)
        }
        #expect(throws: LLMError.cloud(.openai, .invalidResponse("server_error"))) {
            try OpenAIResponsesClient.parse(self.json(#"{"status":"failed","error":{"code":"server_error","message":"x"},"output":[]}"#), ms: 1)
        }
        #expect(throws: LLMError.cloud(.openai, .invalidResponse("no output"))) {
            try OpenAIResponsesClient.parse(self.json(#"{"status":"completed"}"#), ms: 1)
        }
    }

    /// OpenAI zitiert bei 401 Teile des Schlüssels: der Text wird verworfen. Guthaben/Grenzen (429 mit `insufficient_quota`
    /// als Typ oder Code) wartet nicht.
    @Test func responsesErrors() async {
        let request = ChatRequest(model: "gpt-6.2-sol", messages: [ChatMessage(role: .user, content: "x")])
        func client(_ body: String, _ status: Int, retry: CloudRetry = .none) -> OpenAIResponsesClient {
            OpenAIResponsesClient(key: Self.key, session: CloudStub.session(json: body, status: status), retry: retry)
        }
        #expect(await cloudError(client(#"{"error":{"message":"Incorrect API key provided: \#(Self.key)","type":"invalid_request_error","code":"invalid_api_key"}}"#, 401), request)
            == .cloud(.openai, .unauthorized(401)))
        #expect(await cloudError(client(#"{"error":{"message":"The model `gpt-x` does not exist","type":"invalid_request_error","code":"model_not_found"}}"#, 404), request)
            == .cloud(.openai, .unknownModel("gpt-6.2-sol")))
        #expect(await cloudError(client("{}", 503), request) == .cloud(.openai, .overloaded))
        #expect(await cloudError(client(#"{"error":{"message":"Unsupported value: 'reasoning.effort' does not support 'none' with this model, key \#(Self.key)","type":"invalid_request_error","code":"unsupported_value"}}"#, 400), request)
            == .cloud(.openai, .http(400, "Unsupported value: 'reasoning.effort' does not support 'none' with this model, key ***")))
        let noWait = CloudRetry(delays: [.seconds(2)], maxWait: .seconds(5), sleep: { _ in Issue.record("gewartet") })
        for body in [#"{"error":{"message":"You exceeded your current quota","type":"insufficient_quota","code":"insufficient_quota"}}"#,
                     #"{"error":{"message":"Credit balance exhausted","type":"insufficient_quota","code":"credit_balance_exhausted"}}"#,
                     #"{"error":{"message":"Spend limit","type":"invalid_request_error","code":"project_spend_limit_exceeded"}}"#] {
            #expect(await cloudError(client(body, 429, retry: noWait), request) == .cloud(.openai, .quotaExceeded))
            #expect(CloudStub.count == 1)
        }
    }

    /// Zwei Schritte über AgentLoop und Router: der zweite Request trägt Nachdenken (verschlüsselt) und Aufruf unverändert und
    /// das Ergebnis mit derselben `call_id`; dazu Anweisungen, Werkzeuge und Schlüssel nur im Header.
    @Test func responsesToolLoopCarriesReasoningAndCallID() async throws {
        let first = #"{"status":"completed","output":[{"id":"rs_1","type":"reasoning","summary":[],"encrypted_content":"ENC1"},{"id":"fc_1","type":"function_call","status":"completed","call_id":"call_abc","name":"open","arguments":"{\"app\":\"Mail\"}"}],"usage":{"input_tokens":100,"output_tokens":20}}"#
        let second = #"{"status":"completed","output":[{"id":"rs_2","type":"reasoning","summary":[],"encrypted_content":"ENC2"},{"id":"msg_2","type":"message","role":"assistant","phase":"final_answer","status":"completed","content":[{"type":"output_text","text":"Mail ist offen."}]}],"usage":{"input_tokens":150,"input_tokens_details":{"cached_tokens":100},"output_tokens":8}}"#
        let session = CloudStub.session([CloudStub.Reply(body: Data(first.utf8)), CloudStub.Reply(body: Data(second.utf8))])
        var s = Settings()
        s.language = "de"
        s.model = ModelSelection(provider: .openai, id: "gpt-6.2-sol")
        let settings = s
        let provider = FakeProvider(names: ["open"], result: { _ in .ok("Opened Mail.") })
        let executor = ToolExecutor(providers: [provider], policy: { ApprovalPolicy() }, announcer: FakeAnnouncer(), confirmer: FakeConfirmer())
        let router = ModelRouter(ollama: FakeLLM([]), key: { $0 == .openai ? Self.key : nil },
                                 make: { _, k in OpenAIResponsesClient(key: k, session: session) })
        let agent = AgentLoop(llm: router, executor: executor, settings: { settings })
        var finished: String?
        for await e in agent.run(userText: "Öffne Mail", context: .none) {
            if case .finished(let t) = e { finished = t }
        }
        #expect(finished == "Mail ist offen.")
        #expect(provider.runs.map(\.id) == ["call_abc"])
        let bodies = CloudStub.bodies
        try #require(bodies.count == 2)
        let input = try #require(bodies[1]?["input"]?.arrayValue)
        let firstOutput = try #require(json(first)["output"]?.arrayValue)
        let at = try #require(input.firstIndex(of: firstOutput[0]))
        #expect(Array(input[at...]) == firstOutput + [json(#"{"type":"function_call_output","call_id":"call_abc","output":"Opened Mail."}"#)])
        #expect(bodies[1]?["instructions"] == bodies[0]?["instructions"] && bodies[1]?["tools"] == bodies[0]?["tools"])
        #expect(bodies[1]?["store"] == .bool(false) && bodies[1]?["model"] == .string("gpt-6.2-sol"))
        #expect(!String(decoding: try bodies[1]!.encoded(), as: UTF8.self).contains(Self.key))
    }

    // MARK: - Wiederholen bei Rate-Limit und Überlastung

    func recording(_ policy: CloudRetry) -> (CloudRetry, Box<[Duration]>) {
        let slept = Box<[Duration]>([])
        var p = policy
        p.sleep = { d in slept.mutate { $0.append(d) } }
        return (p, slept)
    }

    static let ok = #"{"choices":[{"message":{"content":"Hallo"},"finish_reason":"stop"}],"usage":{"prompt_tokens":5,"completion_tokens":1}}"#

    /// Retry-After des Servers gilt; danach kommt die Antwort durch.
    @Test func rateLimitHonorsRetryAfter() async throws {
        let (retry, slept) = recording(.bench)
        let session = CloudStub.session([CloudStub.Reply(status: 429, body: Data("{}".utf8), headers: ["Retry-After": "3"]),
                                         CloudStub.Reply(status: 200, body: Data(Self.ok.utf8))])
        let client = OpenAICompatibleClient(config: .google, key: Self.key, session: session, retry: retry)
        let chunks = try await collect(client, ChatRequest(model: "gemini-4-hydrogen", messages: [ChatMessage(role: .user, content: "x")]))
        #expect(chunks.first == .text("Hallo"))
        #expect(slept.value == [.seconds(3)] && CloudStub.count == 2)
    }

    /// Ohne Retry-After: 2, 4, 8, 16, 30 s, dann zählt es als Überlastung (Prüfstand).
    @Test func benchBacksOffExponentially() async {
        let (retry, slept) = recording(.bench)
        let client = AnthropicClient(key: Self.key, session: CloudStub.session(json: "{}", status: 529), retry: retry)
        #expect(await cloudError(client, ChatRequest(model: "claude-haiku-5-5", messages: [])) == .cloud(.anthropic, .overloaded))
        #expect(slept.value == [2, 4, 8, 16, 30].map { .seconds($0) } && CloudStub.count == 6)
    }

    /// App: höchstens eine kurze Wiederholung; nennt der Server mehr, als Zeit ist, wird nicht gewartet.
    @Test func appRetriesOnceAndShortly() async {
        let request = ChatRequest(model: "gpt-6.2-sol", messages: [ChatMessage(role: .user, content: "x")])
        let (retry, slept) = recording(.app)
        let client = OpenAIResponsesClient(key: Self.key, session: CloudStub.session(json: "{}", status: 429), retry: retry)
        #expect(await cloudError(client, request) == .cloud(.openai, .rateLimited))
        #expect(slept.value == [.seconds(2)] && CloudStub.count == 2)
        let (patient, none) = recording(.app)
        let long = OpenAIResponsesClient(key: Self.key, session: CloudStub.session(
            CloudStub.Reply(status: 429, body: Data("{}".utf8), headers: ["retry-after": "30"])), retry: patient)
        #expect(await cloudError(long, request) == .cloud(.openai, .rateLimited))
        #expect(none.value.isEmpty && CloudStub.count == 1)
    }

    @Test func retryAfterSources() {
        func response(_ headers: [String: String]) -> HTTPURLResponse {
            HTTPURLResponse(url: URL(string: "https://example.com")!, statusCode: 429, httpVersion: nil, headerFields: headers)!
        }
        #expect(CloudHTTP.retryAfter(response(["retry-after-ms": "1500"]), data: Data()) == .milliseconds(1500))
        #expect(CloudHTTP.retryAfter(response(["Retry-After": "2.5"]), data: Data()) == .milliseconds(2500))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = TimeZone(identifier: "GMT")
        date.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        #expect(CloudHTTP.retryAfter(response(["Retry-After": date.string(from: now.addingTimeInterval(7))]), data: Data(), now: now)
            == .seconds(7))
        let gemini = #"[{"error":{"code":429,"status":"RESOURCE_EXHAUSTED","details":[{"@type":"type.googleapis.com/google.rpc.RetryInfo","retryDelay":"37s"}]}}]"#
        #expect(CloudHTTP.retryAfter(response([:]), data: Data(gemini.utf8)) == .seconds(37))
        #expect(CloudHTTP.retryAfter(response([:]), data: Data("{}".utf8)) == nil)
    }

    // MARK: - Router

    @Test func routerSendsOllamaNamesUnchanged() async throws {
        let ollama = FakeLLM([.chunks([.text("lokal"), .done(ChatStats())])])
        let router = ModelRouter(ollama: ollama, key: { _ in Issue.record("Schlüssel gelesen"); return nil })
        let request = ChatRequest(model: "qwen4-128k", messages: [ChatMessage(role: .user, content: "x")], think: .string("low"))
        #expect(try await collect(router, request) == [.text("lokal"), .done(ChatStats())])
        #expect(ollama.requests.map(\.model) == ["qwen4-128k"])
        try await router.preload(model: "anthropic/claude-haiku-5-5", keepAlive: "30m") // Cloud: nichts zu laden
    }

    @Test func routerWithoutKeySendsNothing() async {
        let router = ModelRouter(ollama: FakeLLM([]), key: { _ in "  " }, make: { _, _ in Issue.record("Client gebaut"); return nil })
        let error = await cloudError(router, ChatRequest(model: "openai/gpt-6.2-sol", messages: []))
        #expect(error == .cloud(.openai, .missingKey))
    }

    @Test func routerStripsPrefixAndPassesKey() async throws {
        let cloud = FakeLLM([.chunks([.text("cloud"), .done(ChatStats())])])
        let seen = Box<[String]>([])
        let router = ModelRouter(ollama: FakeLLM([]), key: { $0 == .anthropic ? Self.key : nil },
                                 make: { p, k in seen.mutate { $0.append("\(p.rawValue):\(k == Self.key)") }; return cloud })
        _ = try await collect(router, ChatRequest(model: "anthropic/claude-haiku-5-5", messages: []))
        #expect(cloud.requests.map(\.model) == ["claude-haiku-5-5"])
        #expect(seen.value == ["anthropic:true"])
    }

    /// Ende zu Ende über den AgentLoop: der Schlüssel steht weder im Protokoll noch in der Meldung; die Protokollzeile nennt
    /// Anbieter, Modell und Tokens.
    @Test func keyNeverReachesTraceOrMessages() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-cloud-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let trace = TraceLog(directory: dir, enabled: true)
        var s = Settings()
        s.language = "de"
        s.model = ModelSelection(provider: .anthropic, id: "claude-haiku-5-5")
        let settings = s
        let executor = ToolExecutor(providers: [FakeProvider(names: ["open"])], policy: { ApprovalPolicy() },
                                    announcer: FakeAnnouncer(), confirmer: FakeConfirmer())
        for (status, body) in [
            (200, #"{"stop_reason":"end_turn","content":[{"type":"text","text":"Erledigt nichts."}],"usage":{"input_tokens":10,"cache_read_input_tokens":90,"output_tokens":3}}"#),
            (401, #"{"error":{"message":"bad key \#(Self.key)"}}"#),
        ] {
            let session = CloudStub.session(json: body, status: status)
            let router = ModelRouter(ollama: FakeLLM([]), key: { _ in Self.key }, make: { _, k in AnthropicClient(key: k, session: session) })
            let agent = AgentLoop(llm: router, executor: executor, settings: { settings }, trace: trace)
            var texts: [String] = []
            for await e in agent.run(userText: "Hallo", context: .none) {
                switch e {
                case .failed(let m, _): texts.append(m)
                case .finished(let t): texts.append(t)
                default: break
                }
            }
            #expect(!texts.isEmpty && !texts.joined().contains(Self.key))
            #expect(CloudStub.headers["x-api-key"] == Self.key)
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        let log = try files.map { try String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8) }.joined()
        #expect(!log.contains(Self.key) && !log.contains("SECRET"))
        let llm = try #require(log.split(separator: "\n").map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            .first { $0?["kind"] as? String == "llm" } ?? nil)
        #expect(llm["provider"] as? String == "anthropic" && llm["model"] as? String == "claude-haiku-5-5")
        #expect(llm["promptTokens"] as? Int == 100 && llm["cachedPromptTokens"] as? Int == 90)
    }
}

/// Kleiner Behälter für Werte aus `@Sendable`-Closures.
final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ v: T) { stored = v }
    var value: T { lock.withLock { stored } }
    func mutate(_ f: (inout T) -> Void) { lock.withLock { f(&stored) } }
}
