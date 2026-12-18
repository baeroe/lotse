import AppKit
import Testing
@testable import LotseMac

@Suite struct AppMenuTests {
    func item(_ menu: NSMenu, _ action: String) -> NSMenuItem? {
        menu.items.compactMap(\.submenu).flatMap(\.items).first { $0.action == NSSelectorFromString(action) }
    }

    /// Ohne Hauptmenü reicht AppKit ⌘C/⌘V/⌘W nicht an Textfelder und Fenster weiter (Lotse ist LSUIElement).
    @Test func editAndWindowShortcutsGoToTheResponderChain() throws {
        let menu = AppMenu.make()
        let expected: [(String, String, NSEvent.ModifierFlags)] = [
            ("undo:", "z", .command), ("redo:", "z", [.command, .shift]), ("cut:", "x", .command), ("copy:", "c", .command),
            ("paste:", "v", .command), ("selectAll:", "a", .command), ("performClose:", "w", .command),
        ]
        for (action, key, modifiers) in expected {
            let entry = try #require(item(menu, action), "\(action)")
            #expect(entry.keyEquivalent == key, "\(action)")
            #expect(entry.keyEquivalentModifierMask == modifiers, "\(action)")
            #expect(entry.target == nil, "\(action)")
        }
        let titles = menu.items.compactMap(\.submenu).map(\.title)
        #expect(titles.contains("Bearbeiten") && titles.contains("Fenster"))
    }
}
