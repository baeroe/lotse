import Foundation
import Testing
@testable import LotseCore

/// Unsichtbares und Doppelgänger (Variantenwähler, Hangul-Füller, Braille-Leerzeichen, exotische Leerzeichen) behandeln
/// Bestätigungsfenster, Prompt und Gedächtnis gleich.
struct InvisibleTextTests {
    static let invisible = ["\u{FE00}", "\u{FE0F}", "\u{E0100}", "\u{E01EF}", "\u{115F}", "\u{1160}", "\u{3164}", "\u{FFA0}",
                            "\u{2800}", "\u{17B4}", "\u{17B5}", "\u{200B}", "\u{202E}", "\u{7}"]
    static let spaces = ["\u{A0}", "\u{2000}", "\u{2005}", "\u{200A}", "\u{202F}", "\u{205F}", "\u{3000}"]

    @Test(arguments: invisible)
    func invisibleIsShownDroppedAndSanitized(_ c: String) {
        #expect(ChangeText.visible("a\(c)b") == "a⍰b")
        #expect(SystemPrompt.clean("a\(c)b") == "ab")
        #expect(MemoryStore.sanitize("a\(c)b") == "ab")
    }

    @Test(arguments: spaces)
    func exoticSpacesBecomeNormalSpaces(_ c: String) {
        #expect(ChangeText.visible("a\(c)b") == "a b")
        #expect(SystemPrompt.clean("a\(c)b") == "a b")
        #expect(MemoryStore.sanitize("a\(c)\(c)b") == "a b")
    }

    @Test func ordinaryTextStays() {
        let text = "Grüße, 日本語, ❤ und – Gedankenstrich"
        #expect(ChangeText.visible(text) == text && SystemPrompt.clean(text) == text && MemoryStore.sanitize(text) == text)
    }
}
