import Foundation

/// Füllt Ollamas Prompt-Cache mit Systemprompt und Werkzeugen, damit der erste Zug nicht den ganzen Prompt rechnet.
///
/// Zwei Anfragen mit verschiedenem Nutzertext: Ollamas MLX-Runner hält Cache-Stände nur an 8192er-Blockgrenzen und an der
/// Stelle, an der eine Anfrage von der vorigen abweicht. Nach nur einer Aufwärm-Anfrage begann der erste echte Zug bei
/// Token 8191 (gemessen 2026-12-16, `qwen4-128k`, 15 500 Prompt-Tokens: 2,2 s Prompt statt 0,04 s). Die zweite Anfrage weicht
/// ab dem ersten Zeichen des Nutzertexts ab und legt so den Stand direkt hinter Systemprompt und Werkzeugen an.
/// Je Nachdenk-Stufe einzeln: die Stufe ändert den Prompt schon vorn.
public enum PromptWarmUp {
    static let texts = ["ok", "Hallo"]

    public static func run(
        _ llm: any LLMClient, model: String, system: String, tools: [ToolSpec], think: JSONValue, keepAlive: String
    ) async throws {
        for text in texts {
            // Abgebrochen (der Nutzer spricht schon): keine zweite Anfrage neben dem echten Zug.
            try Task.checkCancellation()
            let request = ChatRequest(
                model: model, messages: [ChatMessage(role: .system, content: system), ChatMessage(role: .user, content: text)],
                tools: tools, think: think, keepAlive: keepAlive, options: ["num_predict": .number(1)])
            for try await _ in llm.chat(request) {}
        }
    }
}
