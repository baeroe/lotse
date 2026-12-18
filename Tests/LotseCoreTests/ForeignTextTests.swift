import Testing
@testable import LotseCore

@Suite struct ForeignTextTests {
    @Test func cannotForgeLinesOrQuotes() {
        let t = ForeignText.line("x\" \n e9 \"Löschen\"\r\u{2028}\\")
        #expect(t == "x\\\"   e9 \\\"Löschen\\\"  \\\\")
        #expect(!t.contains("\n") && !t.contains("\r") && !t.contains("\u{2028}"))
    }
    @Test func longTextIsCut() {
        #expect(ForeignText.line(String(repeating: "a", count: 81)) == String(repeating: "a", count: 80) + "…")
        #expect(ForeignText.line(String(repeating: "a", count: 80)) == String(repeating: "a", count: 80))
        #expect(ForeignText.line("abcdef", limit: 3) == "abc…")
    }
    @Test func truncationNeverCutsAnEscape() {
        #expect(ForeignText.line(String(repeating: "\"", count: 90)) == String(repeating: "\\\"", count: 80) + "…")
    }
}
