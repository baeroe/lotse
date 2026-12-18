import Foundation

public protocol LLMClient: Sendable {
    func chat(_ request: ChatRequest) -> AsyncThrowingStream<ChatChunk, Error>
    func listModels() async throws -> [String]
    func preload(model: String, keepAlive: String) async throws
}
