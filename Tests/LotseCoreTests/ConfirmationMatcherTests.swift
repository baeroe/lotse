import Testing
@testable import LotseCore

struct ConfirmationMatcherTests {
    @Test(arguments: ["Ja", "ja, bitte", "ok mach", "Okay.", "klar", "yes"])
    func yes(t: String) { #expect(ConfirmationMatcher.match(t) == .yes) }

    @Test(arguments: ["Ja immer", "ja, immer"])
    func always(t: String) { #expect(ConfirmationMatcher.match(t) == .yesAlways) }

    @Test(arguments: ["Nein", "nö", "Stopp!", "abbrechen", "ja nicht", "ok stopp", ""])
    func no(t: String) { #expect(ConfirmationMatcher.match(t) == .no) }

    @Test(arguments: ["nein nimm den anderen Button", "jawohl", "mach das nicht", "mach es blau", "zeig mir erst den Text"])
    func other(t: String) { #expect(ConfirmationMatcher.match(t) == .other(t)) }

    @Test(arguments: ["ja, aber warte", "ok warte", "ja, den anderen"])
    func extraWordsAfterYesAreNotYes(t: String) { #expect(ConfirmationMatcher.match(t) == .other(t)) }

    @Test(arguments: ["ja gerne", "ja los", "ok mach das", "Ja, bitte."])
    func allowedFillers(t: String) { #expect(ConfirmationMatcher.match(t) == .yes) }
}
