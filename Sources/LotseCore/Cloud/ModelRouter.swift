import Foundation

/// Der eine `LLMClient` für AgentLoop, App und Prüfstand: `ChatRequest.model` als `ModelSelection.qualified`. Ollama-Namen
/// (ohne Anbieter-Präfix) gehen unverändert an den Ollama-Client; `anthropic/…`, `openai/…`, `google/…` an den Cloud-Client,
/// mit dem Schlüssel aus `key` (App: Schlüsselbund; Prüfstand: Umgebung, dann Schlüsselbund) und ohne Präfix im Body.
/// Fehlt der Schlüssel, geht nichts hinaus (`CloudFailure.missingKey`).
public struct ModelRouter: LLMClient {
    public typealias KeyLookup = @Sendable (ModelProvider) -> String?
    public typealias Factory = @Sendable (ModelProvider, String) -> (any LLMClient)?

    private let ollama: any LLMClient
    private let key: KeyLookup
    private let make: Factory

    public init(ollama: any LLMClient, key: @escaping KeyLookup, make: @escaping Factory = ModelRouter.cloudClient) {
        self.ollama = ollama
        self.key = key
        self.make = make
    }

    /// App: höchstens eine kurze Wiederholung bei Rate-Limit oder Überlastung (`CloudRetry.app`).
    public static let cloudClient: Factory = cloudClient(retry: .app)

    public static func cloudClient(retry: CloudRetry) -> Factory {
        { provider, key in
            switch provider {
            case .anthropic: AnthropicClient(key: key, retry: retry)
            case .openai: OpenAIResponsesClient(key: key, retry: retry)
            case .google: OpenAICompatibleClient(config: .google, key: key, retry: retry)
            case .ollama: nil
            }
        }
    }

    public func chat(_ request: ChatRequest) -> AsyncThrowingStream<ChatChunk, Error> {
        let selection = ModelSelection.parse(request.model)
        guard selection.provider.isCloud else { return ollama.chat(request) }
        let key = key, make = make
        return AsyncThrowingStream { continuation in
            // Der Schlüsselbund kann blockieren (Zugriffsfrage): nicht im Aufrufer lesen.
            let task = Task {
                guard let secret = key(selection.provider)?.trimmingCharacters(in: .whitespacesAndNewlines), !secret.isEmpty,
                      let client = make(selection.provider, secret) else {
                    continuation.finish(throwing: LLMError.cloud(selection.provider, .missingKey))
                    return
                }
                var cloud = request
                cloud.model = selection.id
                do {
                    for try await chunk in client.chat(cloud) { continuation.yield(chunk) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Installierte Ollama-Modelle (der Reiter zeigt Cloud-Modelle aus `ModelProvider.knownModels`).
    public func listModels() async throws -> [String] { try await ollama.listModels() }

    /// Vorladen gibt es nur bei Ollama.
    public func preload(model: String, keepAlive: String) async throws {
        guard !ModelSelection.parse(model).provider.isCloud else { return }
        try await ollama.preload(model: model, keepAlive: keepAlive)
    }
}
