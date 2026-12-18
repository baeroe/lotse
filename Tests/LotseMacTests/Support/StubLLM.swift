import LotseCore

/// Beantwortet nur `listModels()`: mit Namen oder mit einem Fehler.
struct StubLLM: LLMClient {
    struct Down: Error {}
    var models: [String]?

    func chat(_ request: ChatRequest) -> AsyncThrowingStream<ChatChunk, Error> { AsyncThrowingStream { $0.finish() } }
    func listModels() async throws -> [String] {
        guard let models else { throw Down() }
        return models
    }
    func preload(model: String, keepAlive: String) async throws {}
}
