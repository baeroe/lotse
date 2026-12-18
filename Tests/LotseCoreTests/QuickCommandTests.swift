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
}
