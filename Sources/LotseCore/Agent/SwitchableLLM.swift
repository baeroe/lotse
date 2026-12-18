import Foundation

/// Ollama-Client, dessen Adresse sich im Betrieb ändern lässt (Einstellungen neu geladen); der nächste Aufruf nutzt sie.
public final class SwitchableLLM: LLMClient, @unchecked Sendable {
    private let lock = NSLock()
    private var baseURL: URL
    private let make: @Sendable (URL) -> any LLMClient

    public init(baseURL: URL, make: @escaping @Sendable (URL) -> any LLMClient = { OllamaClient(baseURL: $0) }) {
        self.baseURL = baseURL
        self.make = make
    }

    public func setBaseURL(_ url: URL) { lock.withLock { baseURL = url } }
    private var client: any LLMClient { lock.withLock { make(baseURL) } }

    public func chat(_ request: ChatRequest) -> AsyncThrowingStream<ChatChunk, Error> { client.chat(request) }
    public func listModels() async throws -> [String] { try await client.listModels() }
    public func preload(model: String, keepAlive: String) async throws { try await client.preload(model: model, keepAlive: keepAlive) }
}
