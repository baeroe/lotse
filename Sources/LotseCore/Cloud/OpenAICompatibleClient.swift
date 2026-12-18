import Foundation

/// Chat Completions (`POST <basis>/chat/completions`, `Authorization: Bearer …`) für Googles OpenAI-kompatible
/// Gemini-Schnittstelle (OpenAI selbst geht über die Responses API, `OpenAIResponsesClient`). Werkzeuge als `function`,
/// Bilder als `image_url` mit data-URI. Tool-Nachrichten tragen keine Bilder: ein Bildschirmfoto aus einem Werkzeug geht als
/// Nutzernachricht direkt hinter die Tool-Nachrichten des Schritts.
/// Die rohen `tool_calls` der Antwort gehen im Zug unverändert zurück (`providerData`; Gemini hängt dort Denk-Signaturen an).
public struct OpenAICompatibleClient: LLMClient {
    public struct Config: Sendable {
        public var provider: ModelProvider
        public var baseURL: URL

        public static let google = Config(provider: .google, baseURL: URL(string: "https://generativelanguage.googleapis.com/v1beta/openai/")!)
    }

    private let config: Config
    private let key: String
    private let session: URLSession
    private let retry: CloudRetry

    public init(config: Config, key: String, session: URLSession? = nil, retry: CloudRetry = .app) {
        self.config = config
        self.key = key
        self.session = session ?? CloudHTTP.makeSession()
        self.retry = retry
    }

    public func chat(_ request: ChatRequest) -> AsyncThrowingStream<ChatChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let start = ContinuousClock.now
                    let json = try await CloudHTTP.post(
                        config.baseURL.appendingPathComponent("chat/completions"), body: Self.body(for: request, provider: config.provider),
                        headers: ["Authorization": "Bearer \(key)"], provider: config.provider, model: request.model, key: key, session: session,
                        retry: retry)
                    for chunk in try Self.parse(json, provider: config.provider, ms: CloudHTTP.ms(since: start)) { continuation.yield(chunk) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func listModels() async throws -> [String] { config.provider.knownModels }
    public func preload(model: String, keepAlive: String) async throws {}

    // MARK: - Anfrage

    /// Nachdenk-Stufe → `reasoning_effort` (Abbildung in `docs/models.md`, Stand 2026-12-17), Google (Gemini 4): Aus →
    /// `minimal` (dort wie low, Gemini 3/4 können nicht ganz aus), Niedrig → low, Mittel → medium, Hoch → high, An → medium,
    /// Rohwert unverändert.
    static func reasoningEffort(think: JSONValue) -> String {
        switch ThinkLevel(think) {
        case .off: return "minimal"
        case .low: return "low"
        case .medium, .on: return "medium"
        case .high: return "high"
        case .other(let raw): return raw
        }
    }

    static func body(for request: ChatRequest, provider: ModelProvider) -> JSONValue {
        var body: [String: JSONValue] = [
            "model": .string(request.model),
            "messages": .array(messages(request.messages, provider: provider)),
            "reasoning_effort": .string(reasoningEffort(think: request.think)),
        ]
        if !request.tools.isEmpty {
            body["tools"] = .array(request.tools.map { tool in
                .object(["type": .string("function"), "function": .object([
                    "name": .string(tool.name), "description": .string(tool.description), "parameters": tool.parameters,
                ])])
            })
        }
        return .object(body)
    }

    /// Google bekommt in Tool-Nachrichten zusätzlich den Funktionsnamen (Gemini ordnet Ergebnisse nach Namen zu).
    static func messages(_ input: [ChatMessage], provider: ModelProvider) -> [JSONValue] {
        var out: [JSONValue] = []
        var pendingImages: [(name: String, images: [Data])] = []
        func flushImages() {
            guard !pendingImages.isEmpty else { return }
            var parts: [JSONValue] = []
            for entry in pendingImages {
                parts.append(text("Image returned by the tool call \(entry.name) above."))
                parts += entry.images.map(imagePart)
            }
            out.append(.object(["role": .string("user"), "content": .array(parts)]))
            pendingImages = []
        }
        for m in input {
            if m.role != .tool { flushImages() }
            switch m.role {
            case .system:
                out.append(.object(["role": .string("system"), "content": .string(m.content)]))
            case .user:
                if m.images.isEmpty {
                    out.append(.object(["role": .string("user"), "content": .string(m.content)]))
                } else {
                    out.append(.object(["role": .string("user"), "content": .array([text(m.content)] + m.images.map(imagePart))]))
                }
            case .assistant:
                var msg: [String: JSONValue] = ["role": .string("assistant")]
                if case .array(let raw)? = m.providerData?["tool_calls"], !raw.isEmpty {
                    msg["tool_calls"] = .array(raw)
                } else if !m.toolCalls.isEmpty {
                    msg["tool_calls"] = .array(m.toolCalls.map(toolCall))
                }
                msg["content"] = m.content.isEmpty && msg["tool_calls"] != nil ? .null : .string(m.content)
                out.append(.object(msg))
            case .tool:
                var msg: [String: JSONValue] = [
                    "role": .string("tool"), "tool_call_id": .string(m.toolCallID ?? ""),
                    "content": .string(m.content.isEmpty ? "(empty)" : m.content),
                ]
                if provider == .google, let name = m.toolName { msg["name"] = .string(name) }
                out.append(.object(msg))
                if !m.images.isEmpty { pendingImages.append((m.toolName ?? "tool", m.images)) }
            }
        }
        flushImages()
        return out
    }

    private static func text(_ s: String) -> JSONValue { .object(["type": .string("text"), "text": .string(s)]) }

    private static func imagePart(_ data: Data) -> JSONValue {
        .object(["type": .string("image_url"), "image_url": .object([
            "url": .string("data:\(CloudHTTP.mediaType(data));base64,\(data.base64EncodedString())"),
        ])])
    }

    private static func toolCall(_ c: ToolCall) -> JSONValue {
        let args = (try? c.arguments.encoded()).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return .object(["id": .string(c.id), "type": .string("function"), "function": .object([
            "name": .string(c.name), "arguments": .string(args),
        ])])
    }

    // MARK: - Antwort

    static func parse(_ json: JSONValue, provider: ModelProvider, ms: Int) throws -> [ChatChunk] {
        guard let choice = json["choices"]?.arrayValue?.first, let message = choice["message"] else {
            throw LLMError.cloud(provider, .invalidResponse("no choices"))
        }
        if let refusal = message["refusal"]?.stringValue, !refusal.isEmpty { throw LLMError.cloud(provider, .refused) }
        switch choice["finish_reason"]?.stringValue {
        case "content_filter": throw LLMError.cloud(provider, .refused)
        case "length": throw LLMError.cloud(provider, .truncated)
        default: break
        }
        var chunks: [ChatChunk] = []
        if let text = message["content"]?.stringValue, !text.isEmpty { chunks.append(.text(text)) }
        var raw: [JSONValue] = []
        for (i, call) in (message["tool_calls"]?.arrayValue ?? []).enumerated() {
            // Ohne ID (kommt bei kompatiblen Servern vor) eine eigene, auch in der rohen Form, damit Ergebnis und Aufruf passen.
            guard case .object(var obj) = call else { continue }
            let id = obj["id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? "call_\(i + 1)"
            obj["id"] = .string(id)
            raw.append(.object(obj))
            let function = obj["function"]
            let args = function?["arguments"]?.stringValue.flatMap { try? JSONValue.parse(Data($0.utf8)) } ?? .object([:])
            chunks.append(.toolCall(ToolCall(id: id, name: function?["name"]?.stringValue ?? "", arguments: args)))
        }
        if !raw.isEmpty { chunks.append(.providerData(.object(["tool_calls": .array(raw)]))) }
        chunks.append(.done(stats(json["usage"], ms: ms)))
        return chunks
    }

    /// Gecachte Tokens aus `prompt_tokens_details.cached_tokens`. Ausgabe mindestens `total - prompt`: Gemini zählt das
    /// Nachdenken dort mit, aber nicht in `completion_tokens`.
    static func stats(_ usage: JSONValue?, ms: Int) -> ChatStats {
        func int(_ v: JSONValue?) -> Int { Int(v?.doubleValue ?? 0) }
        let prompt = int(usage?["prompt_tokens"])
        let output = max(int(usage?["completion_tokens"]), int(usage?["total_tokens"]) - prompt)
        return ChatStats(promptTokens: prompt, cachedPromptTokens: int(usage?["prompt_tokens_details"]?["cached_tokens"]),
                         outputTokens: output, evalMs: ms)
    }
}
