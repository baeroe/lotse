import Foundation
import Testing
@testable import LotseCore

@Suite struct SwitchableLLMTests {
    struct Tagged: LLMClient {
        let url: URL
        func chat(_ request: ChatRequest) -> AsyncThrowingStream<ChatChunk, Error> { AsyncThrowingStream { $0.finish() } }
        func listModels() async throws -> [String] { [url.absoluteString] }
        func preload(model: String, keepAlive: String) async throws {}
    }

    @Test func newBaseURLAppliesToNextCall() async throws {
        let llm = SwitchableLLM(baseURL: URL(string: "http://127.0.0.1:1")!) { Tagged(url: $0) }
        #expect(try await llm.listModels() == ["http://127.0.0.1:1"])
        llm.setBaseURL(URL(string: "http://localhost:2")!)
        #expect(try await llm.listModels() == ["http://localhost:2"])
    }
}
