import Foundation
import Testing
@testable import LotseMac

@Suite struct KeyboardLayoutTests {
    let layout = KeyboardLayout.current()

    /// QWERTZ: z liegt auf dem US-y (16), y auf dem US-z (6).
    @Test(.enabled(if: UserDefaults(suiteName: "com.apple.HIToolbox")?.string(forKey: "AppleCurrentKeyboardLayoutInputSourceID")
                   == "com.apple.keylayout.German"))
    func germanLayoutSwapsZAndY() {
        #expect(layout.character(for: 16) == "z")
        #expect(layout.character(for: 6) == "y")
    }

    @Test func everyLetterAndDigitIsOnAKey() {
        let shown = Set((0..<128).compactMap { layout.character(for: $0) })
        for c in "abcdefghijklmnopqrstuvwxyz0123456789" { #expect(shown.contains(String(c)), "\(c)") }
    }

    @Test func unknownCodeIsNil() {
        #expect(layout.character(for: 999) == nil)
    }
}
