import Foundation
import Testing
@testable import LotseCore

@Suite struct QuickCommandTests {
    @Test(arguments: [
        ("öffne Safari", "Safari"), ("Öffne Safari.", "Safari"), ("Öffne bitte Google Chrome!", "Google Chrome"),
        ("öffne mal den Finder", "Finder"), ("Starte die App Notizen", "Notizen"), ("open Visual Studio Code", "Visual Studio Code"),
        ("Open the Finder please", "Finder"), ("Launch Spotify", "Spotify"), ("ouvre Safari", "Safari"), ("Ouvre l’app Mail", "Mail"),
        ("ouvre l'Inventaire", "Inventaire"), ("apri Safari", "Safari"), ("apri l'app Note", "Note"), ("abre Safari", "Safari"),
        ("Abre la aplicación Notas", "Notas"), ("  öffne   vs code  ", "vs code"),
    ])
    func recognizesOpenApp(text: String, name: String) {
        #expect(QuickCommand.parse(text) == .openApp(name))
    }

    @Test(arguments: [
        "öffne", "öffne bitte", "Öffne die Mail von Ada und antworte ihr kurz", "öffne example.com", "öffne https://example.com",
        "Was ist offen?", "Mach Safari auf", "öffne /Applications/Safari.app", "öffne -n Safari", "Safari öffnen",
        "öffne den", "Kannst du Safari öffnen?",
    ])
    func everythingElseGoesToTheModel(text: String) {
        #expect(QuickCommand.parse(text) == nil)
    }

    @Test(arguments: [
        ("Zeig mir den Agenten, der mich braucht", QuickCommand.Attention.jump), ("Spring hin", .jump), ("Show me the agent.", .jump),
        ("Montre-moi l’agent", .jump), ("Mostrami l'agente", .jump), ("Muéstrame el agente que me necesita", .jump),
        ("Erlaub das", .allow), ("Erlaube das bitte", .allow), ("Allow it", .allow), ("autorise", .allow), ("Consenti", .allow),
        ("Permítelo", .allow), ("Lehn ab", .deny), ("lehne das ab", .deny), ("Deny", .deny), ("Refuse", .deny), ("Rifiuta", .deny),
        ("Recházalo", .deny), ("Erledigt!", .dismiss), ("Hak das ab", .dismiss), ("dismiss it", .dismiss), ("C’est fait", .dismiss),
        ("Fatto", .dismiss), ("Hecho", .dismiss),
    ])
    func recognizesAttention(text: String, command: QuickCommand.Attention) {
        #expect(QuickCommand.parse(text) == .attention(command))
    }

    /// Fragen und längere Sätze gehen ans Modell.
    @Test(arguments: ["Welcher Agent braucht mich?", "Was machen meine Agenten?", "Erlaub das Löschen", "Lehn die Mail ab", "Erledigt ist gar nichts"])
    func attentionQuestionsGoToTheModel(text: String) {
        #expect(QuickCommand.parse(text) == nil)
    }

    /// Springen und Antworten gelten dem obersten passenden Eintrag, Abhaken dem obersten erledigten; ohne Treffer nil.
    @Test func attentionCalls() {
        let now = Date()
        let items = [
            AttentionItem(id: "a2", session: "s2", kind: .question, place: "billing", since: now, answers: [.option(0, "A")]),
            AttentionItem(id: "a1", session: "s1", kind: .permission, place: "shop", since: now, answers: [.allow, .deny]),
            AttentionItem(id: "a3", session: "s3", kind: .done, place: "docs", since: now),
        ]
        #expect(QuickCommand.call(.jump, items: items)?.arguments == .object(["id": .string("a2")]))
        #expect(QuickCommand.call(.allow, items: items)?.arguments == .object(["id": .string("a1"), "answer": .string("allow")]))
        #expect(QuickCommand.call(.deny, items: items)?.name == "attention_answer")
        #expect(QuickCommand.call(.dismiss, items: items)?.arguments == .object(["id": .string("a3")]))
        #expect(QuickCommand.call(.allow, items: [items[0], items[2]]) == nil)
        #expect(QuickCommand.call(.jump, items: []) == nil)
    }
}
