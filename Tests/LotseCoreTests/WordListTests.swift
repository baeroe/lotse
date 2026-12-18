import Foundation
import Testing
@testable import LotseCore

/// Eigene Wörter (`words.md`): Lesen, Ersetzen, Hinweis an den Endpunkt, bestätigter Stand.
@Suite struct WordListTests {
    @Test func parsesTermsReplacementsCommentsAndBlankLines() {
        let list = WordList("""
        # Projekte
          SHOP-59

        BILL
        Ticketshop 59 → SHOP-59
        A -> Ada
          #  auch eingerückt ein Kommentar
        BILL
        """)
        #expect(list.terms == ["SHOP-59", "BILL", "Ada"]) // Dateireihenfolge, ohne Doppelte, `gewollt` zählt mit
        #expect(list.replacements == [WordList.Replacement(heard: "Ticketshop 59", wanted: "SHOP-59"), WordList.Replacement(heard: "A", wanted: "Ada")])
        #expect(list.problems.isEmpty)
        #expect(WordList("").isEmpty && WordList(data: nil).isEmpty && WordList("# nur Kommentar\n\n").isEmpty)
    }

    @Test func invalidLinesAreIgnoredAndReported() {
        let list = WordList("PORT →\n→ PORT\nA → B → C\n-- → x\nBILL\n  ->  ")
        #expect(list.terms == ["BILL"] && list.replacements.isEmpty)
        #expect(list.problems == [.emptySide(line: 1), .emptySide(line: 2), .severalArrows(line: 3), .noWord(line: 4), .emptySide(line: 6)])
        #expect(list.problems[0].message == "Zeile 1 ignoriert: vor oder nach dem Pfeil fehlt etwas.")
        #expect(WordList(data: Data([0xFF, 0xFE, 0x00])).problems == [.notText])
    }

    @Test func atMostAThousandEntries() {
        let text = (1...1003).map { "Wort\($0)" }.joined(separator: "\n") + "\nx →\n"
        let list = WordList(text)
        #expect(list.terms.count == WordList.maxEntries && list.terms.last == "Wort1000")
        #expect(list.problems == [.emptySide(line: 1004), .tooMany(ignored: 3)])
        #expect(list.problems[1].message == "Mehr als 1.000 Einträge: 3 ignoriert.")
        // Volle Liste aus Ersetzungen: ein Ausdruck, schnell genug für den Zwischentext.
        let full = WordList((1...1000).map { "wort \($0) → W-\($0)" }.joined(separator: "\n"))
        let start = ContinuousClock.now
        for _ in 0..<20 { _ = full.apply(to: "Bitte wort 7 und wort 1000 und wort 10 prüfen") }
        #expect(full.apply(to: "Bitte wort 7 und wort 1000 und wort 10 prüfen") == "Bitte W-7 und W-1000 und W-10 prüfen")
        #expect(ContinuousClock.now - start < .seconds(1))
    }

    /// Ganze Wörter: davor und danach weder Buchstabe noch Ziffer.
    @Test func replacesWholeWordsOnly() {
        let list = WordList("A → Ada\nTicketshop 59 → SHOP-59")
        #expect(list.apply(to: "A soll das Ticket anlegen") == "Ada soll das Ticket anlegen")
        #expect(list.apply(to: "Frag A.") == "Frag Ada.")
        #expect(list.apply(to: "Ada, Anna und Bad") == "Ada, Anna und Bad") // nicht in Wörtern, und Eingesetztes bleibt
        #expect(list.apply(to: "Ticketshop 59 ist kaputt") == "SHOP-59 ist kaputt")
        #expect(list.apply(to: "Ticketshop 590 und Ticketshop 59a und XTicketshop 59") == "Ticketshop 590 und Ticketshop 59a und XTicketshop 59")
        #expect(list.apply(to: "(Ticketshop 59)") == "(SHOP-59)")
    }

    @Test func ignoresCaseAndFlexibleWhitespace() {
        let list = WordList("Ticket Shop 59 → SHOP-59")
        #expect(list.apply(to: "ticket shop 59") == "SHOP-59")
        #expect(list.apply(to: "TICKET   Shop\n59 bitte") == "SHOP-59 bitte")
        #expect(list.apply(to: "TicketShop 59") == "TicketShop 59") // ohne Leerraum ist es ein anderes Wort
        #expect(WordList("ticket   shop  59 → SHOP-59").replacements.first?.heard == "ticket shop 59")
    }

    /// Ein Durchgang: an jeder Stelle das längste `gehört`, Eingesetztes wird nicht weiter ersetzt.
    @Test func longestFirstAndNoChaining() {
        let list = WordList("Shop → BILL\nTicket Shop 59 → SHOP-59\nBILL → PORT")
        #expect(list.replacements.map(\.heard) == ["Ticket Shop 59", "Shop", "BILL"])
        #expect(list.apply(to: "Ticket Shop 59 und Shop") == "SHOP-59 und BILL") // nicht PORT
        #expect(list.apply(to: "BILL") == "PORT")
        let swap = WordList("eins → zwei\nzwei → eins")
        #expect(swap.apply(to: "eins zwei") == "zwei eins")
        // Gleich lang: das frühere in der Datei; ein doppeltes `gehört` zählt nur einmal.
        let twice = WordList("Ada → Ada\nada → Adam")
        #expect(twice.replacements.count == 1 && twice.apply(to: "ADA") == "Ada")
    }

    @Test func umlautsAndUnicode() {
        let list = WordList("ü → ue\nMünchen → MUC")
        #expect(list.apply(to: "Müller") == "Müller") // Umlaut ist ein Buchstabe: keine Grenze
        #expect(list.apply(to: "ü bleibt nicht") == "ue bleibt nicht")
        #expect(list.apply(to: "nach MÜNCHEN") == "nach MUC")
        #expect(list.apply(to: "nach Mu\u{308}nchen") == "nach MUC") // zerlegt geschrieben (NFD)
        #expect(WordList("Ö → Oe").apply(to: "Öl Ö") == "Öl Oe")
    }

    @Test func hyphensAndSpecialCharacters() {
        let list = WordList("shop-59 → SHOP-59\nC++ → CPP\na.b → X")
        #expect(list.apply(to: "Schau in shop-59 nach") == "Schau in SHOP-59 nach")
        #expect(list.apply(to: "shop-590 und shop 59") == "shop-590 und shop 59")
        #expect(list.apply(to: "Ich mag C++ sehr") == "Ich mag CPP sehr")
        #expect(list.apply(to: "a.b und aXb") == "X und aXb") // Punkt wörtlich, kein Platzhalter
        #expect(WordList("SHOP 59 → SHOP-59").apply(to: "SHOP-59") == "SHOP-59") // Bindestrich ist kein Leerraum
    }

    @Test func promptInFileOrderCapped() {
        #expect(WordList("SHOP-59\nTicketshop 59 → SHOP-59\nBILL\nA → Ada").prompt == "SHOP-59, BILL, Ada")
        let long = (1...200).map { String(format: "Begriff%03d", $0) }
        let prompt = WordList.prompt(long)
        #expect(prompt.count <= WordList.maxPromptCharacters && prompt.hasPrefix("Begriff001, Begriff002"))
        #expect(prompt.count > WordList.maxPromptCharacters - 12 && prompt.hasSuffix("Begriff\(String(format: "%03d", prompt.split(separator: ",").count))"))
        // Ein Begriff, der nicht mehr ganz passt, beendet die Liste (kein halber Begriff, nichts Späteres).
        #expect(WordList.prompt([String(repeating: "x", count: 790), String(repeating: "y", count: 20), "z"]) == String(repeating: "x", count: 790))
        #expect(WordList.prompt([]) == "")
    }

    // MARK: Bestätigter Stand

    private func home() throws -> LotseHome {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-words-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return LotseHome(root: d.resolvingSymlinksInPath())
    }

    /// Wie eigene Anweisungen: von außen Geändertes wartet, bis dahin gilt die bestätigte Fassung; ohne sie gilt nichts.
    @Test func outsideChangesWaitForConfirmation() throws {
        let h = try home()
        defer { try? FileManager.default.removeItem(at: h.root) }
        try Data("SHOP-59\n".utf8).write(to: h.wordsFile)
        let a = ApprovedState.standard(h)
        #expect(a.load(approveExisting: true) == .firstStart(1)) // erster Start bestätigt die vorhandene Datei
        #expect(a.wordList.terms == ["SHOP-59"])
        try Data("SHOP-59\nnein → ja\n".utf8).write(to: h.wordsFile)
        #expect(a.status(.words, WordsSource.key) == .changed)
        #expect(a.wordList.replacements.isEmpty && a.wordList.apply(to: "nein") == "nein")
        let change = try #require(a.pending().first)
        #expect(change.kind == .words && !change.runsCode && ApprovalTexts.kindTitle(change.kind) == "Eigene Wörter")
        #expect(HomeWords(approved: a).load() == WordsState(text: "SHOP-59\n", waiting: true))
        #expect(try a.approve(change))
        #expect(a.wordList.apply(to: "nein") == "ja" && HomeWords(approved: a).load() == WordsState(text: "SHOP-59\nnein → ja\n"))
        // Ohne bestätigten Stand: leere Liste.
        try FileManager.default.removeItem(at: h.approvedFile)
        let b = ApprovedState.standard(h)
        #expect(b.load(approveExisting: false) == .unreadable && b.wordList.isEmpty)
        #expect(b.pending().map(\.kind) == [.words])
    }

    /// Im Reiter Gespeichertes gilt sofort und überschreibt eine wartende Änderung von außen.
    @Test func savingFromTheTabConfirms() throws {
        let h = try home()
        defer { try? FileManager.default.removeItem(at: h.root) }
        let a = ApprovedState.standard(h)
        a.load(approveExisting: true)
        #expect(a.wordList.isEmpty && HomeWords(approved: a).load() == WordsState())
        try Data("nein → ja\n".utf8).write(to: h.wordsFile) // neu von außen: wartet
        #expect(a.status(.words, WordsSource.key) == .new && a.wordList.isEmpty)
        let words = HomeWords(approved: a)
        #expect(words.load() == WordsState(text: "", waiting: true))
        try words.save("Ada\n")
        #expect(a.pending().isEmpty && a.wordList.terms == ["Ada"] && words.load() == WordsState(text: "Ada\n"))
        #expect(throws: WordsError.tooLarge) { try words.save(String(repeating: "x", count: WordList.maxBytes + 1)) }
        #expect(String(data: try Data(contentsOf: h.wordsFile), encoding: .utf8) == "Ada\n")
        // Zu groß von außen: nicht bestätigbar, die bestätigte Fassung gilt weiter.
        try Data(String(repeating: "x", count: WordList.maxBytes + 1).utf8).write(to: h.wordsFile)
        #expect(a.wordList.terms == ["Ada"] && words.load().problem != nil && !words.load().waiting)
    }
}
