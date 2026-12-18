import Foundation

/// Anthropic Messages API über rohes HTTP (`POST /v1/messages`, Stand der Referenz 2026-12-17: `anthropic-version: 2026-10-21`).
///
/// - Prompt-Cache: Haltepunkte auf dem letzten Werkzeug, dem Systemprompt (Werkzeuge + System sind über Züge byte-gleich;
///   Zeit- und Kontextzeile stehen in der Nutzernachricht) und dem letzten Block der letzten Nutzernachricht (im Zug wächst der
///   Verlauf nur hinten an).
/// - Nachdenken nur adaptiv, Tiefe über `output_config.effort` (`effort(for:think:)`); Denkblöcke gehen im Zug unverändert
///   zurück (`ChatMessage.providerData` = alle Inhaltsblöcke der Antwort, auch `fallback`).
/// - `tool_choice` bleibt `auto` (erzwungen ist bei den 5.5-Modellen ein 400), kein Prefill.
/// - Sonnet/Opus 5.5, Fable 5.2: serverseitiger Ersatz bei Ablehnung (`fallbacks: "default"`); Haiku 5.5 hat keinen.
public struct AnthropicClient: LLMClient {
    public static let baseURL = URL(string: "https://api.anthropic.com/v1/")!
    static let version = "2026-10-21"
    static let fallbackBeta = "server-side-fallback-2026-07-01"
    /// Platz für Nachdenken und Antwort; Lotses Antworten sind kurz.
    static let maxTokens = 16_000

    private let baseURL: URL
    private let key: String
    private let session: URLSession
    private let retry: CloudRetry

    public init(key: String, baseURL: URL = AnthropicClient.baseURL, session: URLSession? = nil, retry: CloudRetry = .app) {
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
                        baseURL.appendingPathComponent("messages"), body: Self.body(for: request), headers: Self.headers(model: request.model, key: key),
                        provider: .anthropic, model: request.model, key: key, session: session, retry: retry)
                    for chunk in try Self.parse(json, ms: CloudHTTP.ms(since: start)) { continuation.yield(chunk) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func listModels() async throws -> [String] { ModelProvider.anthropic.knownModels }
    public func preload(model: String, keepAlive: String) async throws {}

    // MARK: - Anfrage

    /// Server-seitiger Ersatz bei Ablehnung nur für Sonnet und Opus 5.5 (bei Haiku 5.5 laut Referenz wirkungslos bzw. 400).
    static func usesFallback(_ model: String) -> Bool {
        model.hasPrefix("claude-sonnet-5-5") || model.hasPrefix("claude-opus-5-5") || model.hasPrefix("claude-fable-5-2")
    }

    static func headers(model: String, key: String) -> [String: String] {
        var h = ["x-api-key": key, "anthropic-version": version]
        if usesFallback(model) { h["anthropic-beta"] = fallbackBeta }
        return h
    }

    /// Nachdenk-Stufe → `thinking` und `output_config.effort` (Abbildung in `docs/models.md`):
    /// Aus: Sonnet 5.5 `between_tools`, Haiku 5.5 `disabled` (beide nur bis effort high erlaubt), Opus 5.5 und Fable 5.2 können nicht aus
    /// (adaptiv); jeweils effort low. Niedrig → low, Mittel → medium, Hoch → high, An → medium; ein Rohwert (xhigh, max) geht
    /// unverändert als effort (dann ohne `thinking`, also adaptiv).
    static func effort(for model: String, think: JSONValue) -> (thinking: JSONValue?, effort: String) {
        switch ThinkLevel(think) {
        case .off:
            if model.hasPrefix("claude-sonnet-5-5") { return (.object(["type": .string("between_tools")]), "low") }
            if model.hasPrefix("claude-haiku-5-5") { return (.object(["type": .string("disabled")]), "low") }
            return (nil, "low")
        case .low: return (nil, "low")
        case .medium, .on: return (nil, "medium")
        case .high: return (nil, "high")
        case .other(let raw): return (nil, raw)
        }
    }

    static func body(for request: ChatRequest) -> JSONValue {
        var body: [String: JSONValue] = [
            "model": .string(request.model),
            "max_tokens": .number(Double(maxTokens)),
            "messages": .array(messages(request.messages.filter { $0.role != .system })),
        ]
        let system = request.messages.filter { $0.role == .system }.map(\.content).joined(separator: "\n\n")
        if !system.isEmpty {
            body["system"] = .array([.object(["type": .string("text"), "text": .string(system), "cache_control": ephemeral])])
        }
        if !request.tools.isEmpty {
            var tools: [JSONValue] = request.tools.map {
                .object(["name": .string($0.name), "description": .string($0.description), "input_schema": $0.parameters])
            }
            if case .object(var last) = tools[tools.count - 1] {
                last["cache_control"] = ephemeral
                tools[tools.count - 1] = .object(last)
            }
            body["tools"] = .array(tools)
        }
        let (thinking, effort) = effort(for: request.model, think: request.think)
        if let thinking { body["thinking"] = thinking }
        body["output_config"] = .object(["effort": .string(effort)])
        if usesFallback(request.model) { body["fallbacks"] = .string("default") }
        return .object(body)
    }

    static let ephemeral: JSONValue = .object(["type": .string("ephemeral")])

    /// Lotses Nachrichten in Anthropic-Form: Rollen user/assistant im Wechsel (aufeinanderfolgende gleiche Rollen werden
    /// zusammengelegt, z. B. mehrere Werkzeug-Ergebnisse), Werkzeug-Ergebnisse als `tool_result` in einer Nutzernachricht,
    /// Bilder als Bildblöcke (auch im `tool_result`). Der letzte Block der letzten Nutzernachricht bekommt einen Haltepunkt.
    static func messages(_ input: [ChatMessage]) -> [JSONValue] {
        var out: [(role: String, blocks: [JSONValue])] = []
        for m in input {
            let role = m.role == .assistant ? "assistant" : "user"
            let blocks = blocks(m)
            if let last = out.last, last.role == role {
                out[out.count - 1].blocks += blocks
            } else {
                out.append((role, blocks))
            }
        }
        if let i = out.indices.last, out[i].role == "user", case .object(var block) = out[i].blocks.last {
            block["cache_control"] = ephemeral
            out[i].blocks[out[i].blocks.count - 1] = .object(block)
        }
        return out.map { .object(["role": .string($0.role), "content": .array($0.blocks)]) }
    }

    private static func blocks(_ m: ChatMessage) -> [JSONValue] {
        switch m.role {
        case .assistant:
            // Eigene Antwort dieses Anbieters: unverändert zurück (Denkblöcke samt Signatur, Ersatz-Marken).
            if case .array(let raw)? = m.providerData, !raw.isEmpty { return raw }
            var out: [JSONValue] = []
            if !m.content.isEmpty { out.append(text(m.content)) }
            out += m.toolCalls.map {
                .object(["type": .string("tool_use"), "id": .string($0.id), "name": .string($0.name), "input": $0.arguments])
            }
            return out.isEmpty ? [text("(No answer.)")] : out
        case .tool:
            var content: [JSONValue] = [text(m.content.isEmpty ? "(empty)" : m.content)]
            content += m.images.map(image)
            return [.object(["type": .string("tool_result"), "tool_use_id": .string(m.toolCallID ?? ""), "content": .array(content)])]
        case .user, .system:
            return [text(m.content.isEmpty ? "(empty)" : m.content)] + m.images.map(image)
        }
    }

    private static func text(_ s: String) -> JSONValue { .object(["type": .string("text"), "text": .string(s)]) }

    private static func image(_ data: Data) -> JSONValue {
        .object(["type": .string("image"), "source": .object([
            "type": .string("base64"), "media_type": .string(CloudHTTP.mediaType(data)), "data": .string(data.base64EncodedString()),
        ])])
    }

    // MARK: - Antwort

    /// Erst `stop_reason` (refusal → Fehler, max_tokens → abgeschnitten), dann die Blöcke nach Typ: Text, Werkzeugaufrufe,
    /// alles zusammen als `providerData` für den nächsten Schritt im Zug.
    static func parse(_ json: JSONValue, ms: Int) throws -> [ChatChunk] {
        switch json["stop_reason"]?.stringValue {
        case "refusal": throw LLMError.cloud(.anthropic, .refused)
        case "max_tokens": throw LLMError.cloud(.anthropic, .truncated)
        default: break
        }
        guard let content = json["content"]?.arrayValue else { throw LLMError.cloud(.anthropic, .invalidResponse("no content")) }
        var chunks: [ChatChunk] = []
        let texts = content.filter { $0["type"]?.stringValue == "text" }.compactMap { $0["text"]?.stringValue }.filter { !$0.isEmpty }
        if !texts.isEmpty { chunks.append(.text(texts.joined(separator: "\n\n"))) }
        for block in content where block["type"]?.stringValue == "tool_use" {
            chunks.append(.toolCall(ToolCall(
                id: block["id"]?.stringValue ?? "", name: block["name"]?.stringValue ?? "", arguments: block["input"] ?? .object([:]))))
        }
        chunks.append(.providerData(.array(content)))
        chunks.append(.done(stats(json["usage"], ms: ms)))
        return chunks
    }

    /// Eingabe gesamt = ungecacht + in den Cache geschrieben + aus dem Cache gelesen.
    static func stats(_ usage: JSONValue?, ms: Int) -> ChatStats {
        func int(_ k: String) -> Int { Int(usage?[k]?.doubleValue ?? 0) }
        let read = int("cache_read_input_tokens"), write = int("cache_creation_input_tokens")
        return ChatStats(promptTokens: int("input_tokens") + read + write, cachedPromptTokens: read, outputTokens: int("output_tokens"),
                         evalMs: ms, cacheWriteTokens: write)
    }
}
