import Foundation

/// Werkzeug `remember` (Gedächtnis/Verlauf-Design, Abschnitt 1): legt einen Eintrag im Gedächtnis an. In „Auto“ prüft der
/// Prüfer, nach Fremdinhalt fragt Lotse immer; die Rückfrage zeigt den Text, so wie er gespeichert wird. Löschen und Bearbeiten nur in den Einstellungen.
public struct MemoryTools: ToolProvider {
    private let store: MemoryStore

    public init(store: MemoryStore) { self.store = store }

    public func specs() async -> [ToolSpec] {
        [
            ToolSpec(
                name: "remember",
                description: "Permanently remembers a short fact (one line, at most \(MemoryStore.maxEntryLength) characters). Depending on the settings, the user confirms saving it.",
                parameters: .object([
                    "type": .string("object"),
                    "properties": .object(["text": .object(["type": .string("string"), "description": .string("What you remember, as a full sentence")])]),
                    "required": .array([.string("text")]),
                ])),
        ]
    }

    public func describe(_ call: ToolCall) async -> ActionDescription {
        guard let text = Self.text(call) else { return ActionDescription(kind: .invalid, summary: Self.missingText) }
        // Der Text steht gekürzt in der Zusammenfassung (Insel, Ankündigung auf Stufe 2/3), ganz in der Rückfrage.
        return ActionDescription(kind: .remember, summary: L("Merke „%@“", ForeignText.line(text, limit: 40)), text: text)
    }

    public func run(_ call: ToolCall) async -> ToolResult {
        guard let text = Self.text(call) else { return .error(Self.missingText) }
        do {
            return try await store.remember(text) ? .ok("Remembered.") : .ok("Already remembered.")
        } catch MemoryError.unreadable {
            return .error("Not saved: memory.md is unreadable (too large, not UTF-8 or no permission); the user has to fix it first.")
        } catch {
            return .error("Not saved: \(error.localizedDescription)")
        }
    }

    static let missingText = ToolError.invalidArguments("remember", [.missing("text", "the fact to remember, as one full sentence")])

    private static func text(_ call: ToolCall) -> String? {
        guard let raw = call.arguments["text"]?.stringValue else { return nil }
        let text = MemoryStore.sanitize(raw)
        return text.isEmpty ? nil : text
    }
}
