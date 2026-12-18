import AppKit
import Foundation
import Testing
@testable import LotseCore

@Suite(.enabled(if: ProcessInfo.processInfo.environment["LOTSE_LIVE"] == "1"))
struct OllamaClientLiveTests {
    let client = OllamaClient(baseURL: Settings().ollamaURL)
    let model = Settings.defaultMainModel

    func collect(_ request: ChatRequest) async throws -> [ChatChunk] {
        var out: [ChatChunk] = []
        for try await chunk in client.chat(request) { out.append(chunk) }
        return out
    }

    @Test func toolCall() async throws {
        let open = ToolSpec(name: "open", description: "Öffnet eine App.", parameters: .object([
            "type": .string("object"),
            "properties": .object(["app": .object(["type": .string("string")])]),
            "required": .array([.string("app")]),
        ]))
        let chunks = try await collect(ChatRequest(
            model: model, messages: [ChatMessage(role: .user, content: "Öffne die App Kalender")],
            tools: [open], think: .bool(false)))
        let calls = chunks.compactMap { if case .toolCall(let c) = $0 { c } else { nil } }
        #expect(calls.first?.arguments["app"] == .string("Kalender"))
    }

    @Test func imageInToolResult() async throws {
        let call = ToolCall(id: "c1", name: "screenshot", arguments: .object([:]))
        let messages = [
            ChatMessage(role: .user, content: "Mach einen Screenshot und sag mir, welche Farbe die rechte Hälfte hat. Antworte auf Deutsch."),
            ChatMessage(role: .assistant, toolCalls: [call]),
            ChatMessage(role: .tool, content: "Screenshot", images: [Self.png()], toolName: "screenshot", toolCallID: "c1"),
        ]
        let chunks = try await collect(ChatRequest(model: model, messages: messages, think: .bool(false)))
        let text = chunks.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined().lowercased()
        #expect(text.contains("blau"), "Antwort: \(text)")
    }

    @Test func listsDefaultModel() async throws {
        #expect(try await client.listModels().contains(model))
    }

    /// 320x160, links rot, rechts blau.
    static func png() -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 320, pixelsHigh: 160, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let pixels = rep.bitmapData!
        for y in 0..<160 {
            for x in 0..<320 {
                let i = y * rep.bytesPerRow + x * 4
                (pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3]) = x < 160 ? (255, 0, 0, 255) : (0, 0, 255, 255)
            }
        }
        return rep.representation(using: .png, properties: [:])!
    }
}
