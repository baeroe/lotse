import Foundation

public struct OllamaClient: LLMClient {
    private let baseURL: URL
    private let session: URLSession

    public init(baseURL: URL, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    public func chat(_ request: ChatRequest) -> AsyncThrowingStream<ChatChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let urlRequest = try makeRequest(path: "api/chat", body: Self.body(for: request))
                    let (bytes, response) = try await send(urlRequest, model: request.model)
                    try await Self.check(response, bytes: bytes, model: request.model)
                    var nextID = 0
                    var finished = false
                    for try await line in bytes.lines where !line.isEmpty {
                        let json = try Self.parseLine(line)
                        if let message = json["message"] {
                            if let text = message["content"]?.stringValue, !text.isEmpty {
                                continuation.yield(.text(text))
                            }
                            for call in message["tool_calls"]?.arrayValue ?? [] {
                                let function = call["function"]
                                nextID += 1
                                continuation.yield(.toolCall(ToolCall(
                                    id: call["id"]?.stringValue ?? "call_\(nextID)",
                                    name: function?["name"]?.stringValue ?? "",
                                    arguments: function?["arguments"] ?? .object([:])
                                )))
                            }
                        }
                        if json["done"]?.boolValue == true {
                            finished = true
                            continuation.yield(.done(Self.stats(json)))
                        }
                    }
                    if !finished { throw LLMError.unreachable(Self.truncated) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Self.mapped(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func listModels() async throws -> [String] {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/tags"))
        request.httpMethod = "GET"
        let (bytes, response) = try await send(request, model: "")
        try await Self.check(response, bytes: bytes, model: "")
        var data = Data()
        for try await byte in bytes { data.append(byte) }
        let models = try JSONValue.parse(data)["models"]?.arrayValue ?? []
        return models.compactMap { $0["name"]?.stringValue }.map { $0.hasSuffix(":latest") ? String($0.dropLast(7)) : $0 }
    }

    public func preload(model: String, keepAlive: String) async throws {
        let body = JSONValue.object(["model": .string(model), "messages": .array([]), "keep_alive": .string(keepAlive)])
        let (bytes, response) = try await send(try makeRequest(path: "api/chat", body: body), model: model)
        try await Self.check(response, bytes: bytes, model: model)
        var finished = false
        do {
            for try await line in bytes.lines where !line.isEmpty {
                finished = try Self.parseLine(line)["done"]?.boolValue == true || finished
            }
        } catch { throw Self.mapped(error) }
        if !finished { throw LLMError.unreachable(Self.truncated) }
    }

    // MARK: - Intern

    private func makeRequest(path: String, body: JSONValue) throws -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try body.encoded()
        return request
    }

    private func send(_ request: URLRequest, model: String) async throws -> (URLSession.AsyncBytes, URLResponse) {
        do {
            return try await session.bytes(for: request)
        } catch let error as URLError where error.code != .cancelled {
            throw LLMError.unreachable(error.localizedDescription)
        }
    }

    private static func check(_ response: URLResponse, bytes: URLSession.AsyncBytes, model: String) async throws {
        guard let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else { return }
        var data = Data()
        for try await byte in bytes { data.append(byte) }
        let message = (try? JSONValue.parse(data))?["error"]?.stringValue ?? String(decoding: data, as: UTF8.self)
        if http.statusCode == 404, message.contains("not found") {
            let parts = message.split(separator: "'", omittingEmptySubsequences: false)
            throw LLMError.modelMissing(parts.count >= 3 ? String(parts[1]) : model)
        }
        throw LLMError.http(http.statusCode, message)
    }

    private static let truncated = "Antwort von Ollama abgebrochen."

    /// Ollama antwortet bei Laufzeitfehlern erst mit 200 und meldet den Fehler dann im Stream.
    private static func parseLine(_ line: String) throws -> JSONValue {
        let json = try JSONValue.parse(Data(line.utf8))
        if let message = json["error"]?.stringValue { throw LLMError.http(200, message) }
        return json
    }

    private static func mapped(_ error: Error) -> Error {
        if let error = error as? URLError, error.code != .cancelled { return LLMError.unreachable(error.localizedDescription) }
        return error
    }

    private static func stats(_ json: JSONValue) -> ChatStats {
        func int(_ key: String) -> Int { Int(json[key]?.doubleValue ?? 0) }
        return ChatStats(
            promptTokens: int("prompt_eval_count"), cachedPromptTokens: int("prompt_eval_cached_count"),
            outputTokens: int("eval_count"), promptMs: int("prompt_eval_duration") / 1_000_000,
            evalMs: int("eval_duration") / 1_000_000, loadMs: int("load_duration") / 1_000_000
        )
    }

    static func body(for request: ChatRequest) -> JSONValue {
        var body: [String: JSONValue] = [
            "model": .string(request.model),
            "messages": .array(request.messages.map(message)),
            "stream": .bool(true),
            "think": request.think,
            "keep_alive": .string(request.keepAlive),
        ]
        if !request.tools.isEmpty {
            body["tools"] = .array(request.tools.map { tool in
                .object(["type": .string("function"), "function": .object([
                    "name": .string(tool.name), "description": .string(tool.description), "parameters": tool.parameters,
                ])])
            })
        }
        if !request.options.isEmpty { body["options"] = .object(request.options) }
        if let format = request.format { body["format"] = format }
        return .object(body)
    }

    private static func message(_ m: ChatMessage) -> JSONValue {
        var dict: [String: JSONValue] = ["role": .string(m.role.rawValue), "content": .string(m.content)]
        if !m.images.isEmpty { dict["images"] = .array(m.images.map { .string($0.base64EncodedString()) }) }
        if !m.toolCalls.isEmpty {
            dict["tool_calls"] = .array(m.toolCalls.map {
                .object(["id": .string($0.id), "function": .object(["name": .string($0.name), "arguments": $0.arguments])])
            })
        }
        if let name = m.toolName { dict["tool_name"] = .string(name) }
        if let id = m.toolCallID { dict["tool_call_id"] = .string(id) }
        return .object(dict)
    }
}
