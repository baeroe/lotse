import Foundation

/// OpenAI über die Responses API (`POST https://api.openai.com/v1/responses`, `Authorization: Bearer …`; Stand der Referenz
/// 2026-12-17). Die GPT-6-Modelle rufen Werkzeuge mit Nachdenken nur hier auf, nicht über Chat Completions.
///
/// - Zustandslos: `store: false`, der Verlauf geht jedes Mal ganz mit. Die `output`-Elemente einer Antwort (Nachdenken mit
///   `encrypted_content`, Nachrichten samt `phase`, `function_call`) gehen im Zug unverändert und in ihrer Reihenfolge zurück
///   (`ChatMessage.providerData`); `include: ["reasoning.encrypted_content"]` fordert das verschlüsselte Nachdenken ausdrücklich an.
/// - Systemprompt als `instructions`; Werkzeuge als `function` mit `strict: false` (wie bisher bei Chat Completions; die
///   Responses API würde das Schema sonst selbst auf strikt umstellen, wo es geht).
/// - Werkzeug-Ergebnisse als `function_call_output` mit derselben `call_id`; Bilder darin als `input_image` (data-URI).
/// - Prompt-Cache automatisch (Anweisungen und Werkzeuge bleiben über Züge byte-gleich); `usage` meldet gelesene und
///   geschriebene Cache-Tokens.
public struct OpenAIResponsesClient: LLMClient {
    public static let baseURL = URL(string: "https://api.openai.com/v1/")!

    private let baseURL: URL
    private let key: String
    private let session: URLSession
    private let retry: CloudRetry

    public init(key: String, baseURL: URL = OpenAIResponsesClient.baseURL, session: URLSession? = nil, retry: CloudRetry = .app) {
        self.key = key
        self.baseURL = baseURL
        self.session = session ?? CloudHTTP.makeSession()
        self.retry = retry
    }

    public func chat(_ request: ChatRequest) -> AsyncThrowingStream<ChatChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let start = ContinuousClock.now
                    let json = try await CloudHTTP.post(
                        baseURL.appendingPathComponent("responses"), body: Self.body(for: request),
                        headers: ["Authorization": "Bearer \(key)"], provider: .openai, model: request.model, key: key, session: session,
                        retry: retry)
                    for chunk in try Self.parse(json, ms: CloudHTTP.ms(since: start)) { continuation.yield(chunk) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func listModels() async throws -> [String] { ModelProvider.openai.knownModels }
    public func preload(model: String, keepAlive: String) async throws {}

    // MARK: - Anfrage

    /// Nachdenk-Stufe → `reasoning.effort` (Abbildung in `docs/models.md`, Stand 2026-12-17): Aus → `none`, wo das Modell es
    /// kann (gpt-6-luna, gpt-6.1-terra), sonst `low` (Sol und Astra lehnen `none` ab); gpt-6-luna immer `none`. Niedrig → low,
    /// Mittel → medium, Hoch → high, An → medium, Rohwert (xhigh, max) unverändert.
    static func reasoningEffort(model: String, think: JSONValue) -> String {
        if model.hasPrefix("gpt-6-luna") { return "none" }
        switch ThinkLevel(think) {
        case .off: return model.hasPrefix("gpt-6.1-terra") ? "none" : "low"
        case .low: return "low"
        case .medium, .on: return "medium"
        case .high: return "high"
        case .other(let raw): return raw
        }
    }

    static func body(for request: ChatRequest) -> JSONValue {
        var body: [String: JSONValue] = [
            "model": .string(request.model),
            "input": .array(input(request.messages.filter { $0.role != .system })),
            "reasoning": .object(["effort": .string(reasoningEffort(model: request.model, think: request.think))]),
            "store": .bool(false),
            "include": .array([.string("reasoning.encrypted_content")]),
        ]
        let system = request.messages.filter { $0.role == .system }.map(\.content).joined(separator: "\n\n")
        if !system.isEmpty { body["instructions"] = .string(system) }
        if !request.tools.isEmpty {
            body["tools"] = .array(request.tools.map {
                .object(["type": .string("function"), "name": .string($0.name), "description": .string($0.description),
                         "parameters": $0.parameters, "strict": .bool(false)])
            })
        }
        return .object(body)
    }

    /// Lotses Nachrichten als `input`-Elemente. Eine Antwort dieses Anbieters geht als ihre rohen `output`-Elemente zurück;
    /// ohne sie (Verlauf früherer Züge) als Assistenten-Nachricht plus `function_call` je Aufruf.
    static func input(_ messages: [ChatMessage]) -> [JSONValue] {
        var out: [JSONValue] = []
        for m in messages {
            switch m.role {
            case .user, .system:
                if m.images.isEmpty {
                    out.append(.object(["role": .string("user"), "content": .string(m.content)]))
                } else {
                    out.append(.object(["role": .string("user"), "content": .array([text(m.content)] + m.images.map(image))]))
                }
            case .assistant:
                if case .array(let raw)? = m.providerData, !raw.isEmpty {
                    out += raw
                    continue
                }
                if !m.content.isEmpty { out.append(.object(["role": .string("assistant"), "content": .string(m.content)])) }
                out += m.toolCalls.map(functionCall)
            case .tool:
                let result = m.content.isEmpty ? "(empty)" : m.content
                let output: JSONValue = m.images.isEmpty ? .string(result) : .array([text(result)] + m.images.map(image))
                out.append(.object(["type": .string("function_call_output"), "call_id": .string(m.toolCallID ?? ""), "output": output]))
            }
        }
        return out
    }

    private static func text(_ s: String) -> JSONValue { .object(["type": .string("input_text"), "text": .string(s)]) }

    private static func image(_ data: Data) -> JSONValue {
        .object(["type": .string("input_image"),
                 "image_url": .string("data:\(CloudHTTP.mediaType(data));base64,\(data.base64EncodedString())")])
    }

    private static func functionCall(_ c: ToolCall) -> JSONValue {
        let args = (try? c.arguments.encoded()).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return .object(["type": .string("function_call"), "call_id": .string(c.id), "name": .string(c.name), "arguments": .string(args)])
    }

    // MARK: - Antwort

    /// Erst `status` (incomplete: `content_filter` → abgelehnt, sonst abgeschnitten; failed → nicht lesbar), dann die
    /// `output`-Elemente nach Typ: Text aus `output_text`, `refusal` → abgelehnt, `function_call` → Aufruf mit `call_id`;
    /// alle Elemente zusammen als `providerData` für den nächsten Schritt im Zug.
    static func parse(_ json: JSONValue, ms: Int) throws -> [ChatChunk] {
        switch json["status"]?.stringValue {
        case "incomplete":
            if json["incomplete_details"]?["reason"]?.stringValue == "content_filter" { throw LLMError.cloud(.openai, .refused) }
            throw LLMError.cloud(.openai, .truncated)
        case "failed", "cancelled":
            throw LLMError.cloud(.openai, .invalidResponse(json["error"]?["code"]?.stringValue ?? "failed"))
        default: break
        }
        guard var output = json["output"]?.arrayValue else { throw LLMError.cloud(.openai, .invalidResponse("no output")) }
        var texts: [String] = []
        var chunks: [ChatChunk] = []
        for (i, item) in output.enumerated() {
            switch item["type"]?.stringValue {
            case "message":
                for part in item["content"]?.arrayValue ?? [] {
                    switch part["type"]?.stringValue {
                    case "refusal": throw LLMError.cloud(.openai, .refused)
                    case "output_text": if let t = part["text"]?.stringValue, !t.isEmpty { texts.append(t) }
                    default: break
                    }
                }
            case "function_call":
                // Ohne `call_id` eine eigene, auch im rohen Element, damit Ergebnis und Aufruf zusammenpassen.
                let id = item["call_id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? "call_\(i + 1)"
                if case .object(var obj) = item, obj["call_id"]?.stringValue != id {
                    obj["call_id"] = .string(id)
                    output[i] = .object(obj)
                }
                let args = item["arguments"]?.stringValue.flatMap { try? JSONValue.parse(Data($0.utf8)) } ?? .object([:])
                chunks.append(.toolCall(ToolCall(id: id, name: item["name"]?.stringValue ?? "", arguments: args)))
            default: break
            }
        }
        if !texts.isEmpty { chunks.insert(.text(texts.joined(separator: "\n\n")), at: 0) }
        if !output.isEmpty { chunks.append(.providerData(.array(output))) }
        chunks.append(.done(stats(json["usage"], ms: ms)))
        return chunks
    }

    /// `input_tokens` enthält gelesene (`cached_tokens`) und geschriebene (`cache_write_tokens`) Cache-Tokens;
    /// `output_tokens` enthält das Nachdenken.
    static func stats(_ usage: JSONValue?, ms: Int) -> ChatStats {
        func int(_ v: JSONValue?) -> Int { Int(v?.doubleValue ?? 0) }
        let details = usage?["input_tokens_details"]
        return ChatStats(promptTokens: int(usage?["input_tokens"]), cachedPromptTokens: int(details?["cached_tokens"]),
                         outputTokens: int(usage?["output_tokens"]), evalMs: ms, cacheWriteTokens: int(details?["cache_write_tokens"]))
    }
}
