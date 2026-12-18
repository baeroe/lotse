import Foundation
import Testing
@testable import LotseCore

private func state(after events: [IslandEvent]) -> IslandState {
    var s = IslandState()
    for e in events { s.reduce(e) }
    return s
}

private let thinking = "Denke nach …"
private let working: [IslandEvent] = [.pttShow, .pttFinish(text: "hallo")]

@Test func startsIdle() {
    #expect(IslandState().mode == .idle)
}

@Test func pttShowAndTranscript() {
    #expect(state(after: [.pttShow]).mode == .listening(transcript: ""))
    #expect(state(after: [.pttShow, .transcript("hallo")]).mode == .listening(transcript: "hallo"))
}

@Test func pttFinishAndDiscard() {
    #expect(state(after: [.pttShow, .pttFinish(text: "  ")]).mode == .idle)
    #expect(state(after: working).mode == .working(user: "hallo", status: thinking, text: ""))
    #expect(state(after: [.pttShow, .pttDiscard]).mode == .idle)
}

@Test func workingStatusToolAndText() {
    #expect(state(after: working + [.agent(.status("x"))]).mode == .working(user: "hallo", status: "x", text: ""))
    #expect(state(after: working + [.agent(.toolStarted(name: "tracker_create_item", summary: "tracker: create_item …"))]).mode
        == .working(user: "hallo", status: "tracker: create_item …", text: ""))
    #expect(state(after: working + [.agent(.textDelta("a")), .agent(.textDelta("b"))]).mode
        == .working(user: "hallo", status: thinking, text: "ab"))
}

/// Gesprochener Text des Zugs bleibt oben stehen, gekürzt um Leerraum am Rand.
@Test func workingShowsTheUsersMessageOfThisTurn() {
    #expect(state(after: [.pttShow, .pttFinish(text: "  Öffne Mail \n")]).mode == .working(user: "Öffne Mail", status: thinking, text: ""))
    // Neuer Zug: nur die neueste Nachricht.
    let second = working + [.agent(.finished(text: "Hi")), .pttShow, .pttFinish(text: "und jetzt?")]
    #expect(state(after: second).mode == .working(user: "und jetzt?", status: thinking, text: ""))
}

/// Zwischentexte des Modells werden ersetzt, nie aneinandergehängt: jede Aktion beendet den laufenden Text.
@Test func intermediateTextsReplaceEachOther() {
    let step1: [IslandEvent] = [.agent(.textDelta("Ich schaue ")), .agent(.textDelta("mir das an."))]
    let tool: [IslandEvent] = [.agent(.toolStarted(name: "screenshot", summary: "Schaue auf den Bildschirm")), .agent(.toolFinished(name: "screenshot", ok: true))]
    #expect(state(after: working + step1).mode == .working(user: "hallo", status: thinking, text: "Ich schaue mir das an."))
    #expect(state(after: working + step1 + [tool[0]]).mode == .working(user: "hallo", status: "Schaue auf den Bildschirm", text: ""))
    #expect(state(after: working + step1 + tool).mode == .working(user: "hallo", status: "Schaue auf den Bildschirm", text: ""))
    let step2 = working + step1 + tool + [.agent(.textDelta("Gefunden."))]
    #expect(state(after: step2).mode == .working(user: "hallo", status: "Schaue auf den Bildschirm", text: "Gefunden."))
    // Ein Aufruf ohne toolStarted (unbekanntes Tool) beendet den Text ebenso.
    let unknown = working + step1 + [.agent(.toolFinished(name: "nope", ok: false)), .agent(.textDelta("Neu."))]
    #expect(state(after: unknown).mode == .working(user: "hallo", status: thinking, text: "Neu."))
    #expect(state(after: working + step1 + [.agent(.status("Lade Modell …"))]).mode == .working(user: "hallo", status: "Lade Modell …", text: ""))
}

/// Am Ende steht nur der Schlusstext (Text des letzten LLM-Aufrufs), nicht die Zwischentexte davor.
@Test func answerIsOnlyTheFinalText() {
    let turn = working + [
        .agent(.textDelta("Ich schaue mir kurz an …")),
        .agent(.toolStarted(name: "tracker_list_items", summary: "tracker: list_items")), .agent(.toolFinished(name: "tracker_list_items", ok: true)),
        .agent(.textDelta("Es gibt keinen Eintrag.")), .agent(.finished(text: "Es gibt keinen Eintrag.")),
    ]
    #expect(state(after: turn).mode == .answer(user: "hallo", text: "Es gibt keinen Eintrag."))
    #expect(state(after: working + [.agent(.finished(text: "\n Fertig. \n"))]).mode == .answer(user: "hallo", text: "Fertig."))
}

/// Ohne Schlusstext gibt es nichts zu zeigen (der Verlauf speichert dann „(Keine Antwort.)“, die Insel zeigt das nicht).
@Test func emptyFinalTextClosesTheIsland() {
    #expect(state(after: working + [.agent(.textDelta("Moment")), .agent(.finished(text: " \n"))]).mode == .idle)
}

/// Die gesprochene Antwort auf eine Rückfrage ist keine neue Nachricht: oben bleibt die des Zugs.
@Test func spokenConfirmAnswerKeepsTheTurnsMessage() {
    let asked = working + [.agent(.textDelta("a")), .confirmAsked("Senden?"), .pttShow]
    #expect(state(after: asked + [.pttFinish(text: "ja"), .confirmResolved]).mode == .working(user: "hallo", status: thinking, text: ""))
}

/// Die einzeilige Statuszeile: der laufende Text, sonst der Status; Zeilenwechsel und Leerraum zusammengezogen.
@Test func workingLine() {
    #expect(IslandMode.working(user: "u", status: "Öffne Safari", text: "").workingLine == "Öffne Safari")
    #expect(IslandMode.working(user: "u", status: "Öffne Safari", text: "\n\nIch  schaue\nnach ").workingLine == "Ich schaue nach")
    #expect(IslandMode.working(user: "u", status: "Öffne Safari", text: " \n").workingLine == "Öffne Safari")
    #expect(IslandMode.answer(user: "u", text: "x").workingLine == nil)
}

@Test func confirmKeepsTheTurnsMessage() {
    let asked = working + [.agent(.textDelta("a")), .confirmAsked("Senden?")]
    #expect(state(after: asked).mode == .confirm(user: "hallo", card: "Senden?"))
    #expect(state(after: asked + [.confirmResolved]).mode == .working(user: "hallo", status: thinking, text: ""))
}

@Test func spokenAnswerToConfirm() {
    let asked = working + [.agent(.textDelta("a")), .confirmAsked("Senden?")]
    #expect(state(after: asked + [.pttShow]).mode == .listening(transcript: ""))
    #expect(state(after: asked + [.pttShow, .confirmResolved]).mode == .working(user: "hallo", status: thinking, text: ""))
    #expect(state(after: asked + [.pttShow, .pttDiscard]).mode == .confirm(user: "hallo", card: "Senden?"))
}

@Test func agentEndings() {
    #expect(state(after: working + [.agent(.finished(text: "Fertig"))]).mode == .answer(user: "hallo", text: "Fertig"))
    #expect(state(after: working + [.agent(.failed(message: "m"))]).mode == .error(message: "m"))
    #expect(state(after: working + [.agent(.cancelled)]).mode == .idle)
}

@Test func dismissAndTimeout() {
    let answer = working + [.agent(.finished(text: "F"))]
    let error = working + [.agent(.failed(message: "m"))]
    #expect(state(after: answer + [.dismiss]).mode == .idle)
    #expect(state(after: answer + [.timeout]).mode == .idle)
    #expect(state(after: answer + [.pttShow]).mode == .listening(transcript: ""))
    #expect(state(after: error + [.dismiss]).mode == .idle)
    #expect(state(after: [.pttShow, .dismiss]).mode == .idle)
    #expect(state(after: working + [.dismiss]) == state(after: working))
    #expect(state(after: working + [.timeout]) == state(after: working))
}

@Test func agentEventsOnlyWhileWorking() {
    #expect(state(after: [.pttShow, .agent(.cancelled)]) == state(after: [.pttShow]))
    let error = working + [.agent(.failed(message: "m"))]
    #expect(state(after: error + [.agent(.cancelled)]) == state(after: error))
    #expect(state(after: [.agent(.textDelta("a"))]) == IslandState())
}

@Test func readingTime() {
    #expect(IslandState.readingTime(for: "") == 4)
    #expect(IslandState.readingTime(for: String(repeating: "a", count: 100)) == 10)
    #expect(IslandState.readingTime(for: String(repeating: "a", count: 1000)) == 30)
}

@Test func strayConfirmResolvedWhileListeningIsIgnored() {
    #expect(state(after: [.pttShow, .confirmResolved]) == state(after: [.pttShow]))
}

@Test func pendingConfirmDuringListening() {
    let asked = working + [.confirmAsked("Senden?"), .pttShow]
    #expect(state(after: asked + [.pttFinish(text: " ")]).mode == .confirm(user: "hallo", card: "Senden?"))
    #expect(state(after: asked + [.dismiss]).mode == .confirm(user: "hallo", card: "Senden?"))
    #expect(state(after: asked + [.pttFinish(text: "ja")]).mode == .listening(transcript: ""))
}

@Test func pttShowFromWorkingListens() {
    #expect(state(after: working + [.pttShow]).mode == .listening(transcript: ""))
}

@Test func speechFailedOnlyWhileListening() {
    #expect(state(after: [.pttShow, .speechFailed("kaputt")]).mode == .error(message: "kaputt"))
    #expect(state(after: [.speechFailed("kaputt")]).mode == .idle)
    #expect(state(after: working + [.speechFailed("kaputt")]).mode == .working(user: "hallo", status: thinking, text: ""))
    // Spricht der Nutzer gerade eine Antwort auf die Rückfrage, ist diese mit dem Fehler erledigt.
    #expect(state(after: working + [.confirmAsked("Senden?"), .pttShow, .speechFailed("kaputt"), .dismiss]).mode == .idle)
}

/// Endet der Zug, während die Rückfrage offen ist (auch beim Sprechen der Antwort), bleibt die Insel nicht in der Frage hängen.
@Test func agentEndLeavesPendingConfirm() {
    let asked = working + [.confirmAsked("Senden?")]
    let answering = asked + [.pttShow]
    #expect(state(after: answering + [.agent(.failed(message: "m"))]).mode == .error(message: "m"))
    #expect(state(after: answering + [.agent(.cancelled)]).mode == .idle)
    #expect(state(after: asked + [.agent(.cancelled)]).mode == .idle)
    #expect(state(after: answering + [.agent(.cancelled), .pttFinish(text: " ")]).mode == .idle)
}

// MARK: Zuhören über der Antwort (verworfen oder leer: die Karte kommt wieder) bzw. über einem Zug (den die App abbricht)

private let acting = working + [.agent(.toolStarted(name: "tracker_create_item", summary: "tracker: create_item"))]

/// Die Sprechtaste bricht einen laufenden Zug ab (Design 5.3): danach gibt es nichts, wohin die Insel zurückkehren könnte.
@Test func listeningOverACancelledTurnEndsInIdle() {
    #expect(state(after: acting + [.pttShow, .pttDiscard]).mode == .idle)
    #expect(state(after: acting + [.pttShow, .transcript("äh"), .pttFinish(text: "  ")]).mode == .idle)
    #expect(state(after: acting + [.pttShow, .dismiss]).mode == .idle)
    // Nachzügler des abgebrochenen Zugs landen nirgends.
    #expect(state(after: acting + [.pttShow, .agent(.finished(text: "Gesendet.")), .pttDiscard]).mode == .idle)
    #expect(state(after: acting + [.pttShow, .agent(.textDelta("x"))]) == state(after: acting + [.pttShow]))
}

@Test func discardedOrEmptyListeningReturnsToTheAnswer() {
    let answered = working + [.agent(.finished(text: "Fertig."))]
    #expect(state(after: answered + [.pttShow, .pttDiscard]).mode == .answer(user: "hallo", text: "Fertig."))
    #expect(state(after: answered + [.pttShow, .pttFinish(text: "")]).mode == .answer(user: "hallo", text: "Fertig."))
    // Esc schließt die Antwort, auch beim Zuhören.
    #expect(state(after: answered + [.pttShow, .dismiss]).mode == .idle)
    // Fehler und Ruhe: wie bisher Ruhe.
    #expect(state(after: working + [.agent(.failed(message: "m")), .pttShow, .pttDiscard]).mode == .idle)
    #expect(state(after: [.pttShow, .pttDiscard]).mode == .idle)
}

@Test func newMessageOverARunningTurnStartsANewOne() {
    let next = acting + [.pttShow, .pttFinish(text: "Nein, lass das")]
    #expect(state(after: next).mode == .working(user: "Nein, lass das", status: thinking, text: ""))
}

/// Beim Zuhören ohne offene Rückfrage läuft kein Zug: eine dennoch gemeldete Frage wird nicht still zur offenen Frage
/// (sonst ließe sie sich mit Sprechtaste+↩ ungesehen bestätigen).
@Test func questionWhileListeningIsIgnored() {
    let asked = acting + [.pttShow, .confirmAsked("Senden?")]
    #expect(state(after: asked) == state(after: acting + [.pttShow]))
    #expect(state(after: asked + [.pttFinish(text: "")]).mode == .idle)
    #expect(state(after: asked + [.pttDiscard, .confirmResolved]).mode == .idle)
}

// MARK: Schwärzen (MCP-Geheimnisse)

@Test func redactReplacesExactValues() {
    #expect(SecretMask.redact("token=Ab1 und Ab1", values: ["Ab1"]) == "token=*** und ***")
    #expect(SecretMask.redact("ab1", values: ["Ab1"]) == "ab1")
}

@Test func maskQueries() {
    #expect(SecretMask.maskQueries("open https://a.test/p?q=1&s=2 und http://b.test/x") == "open https://a.test/p?*** und http://b.test/x")
    #expect(SecretMask.maskQueries(#"{"url":"https:\/\/a.test\/u\/7?sig=ab\/c","x":1}"#) == #"{"url":"https:\/\/a.test\/u\/7?***","x":1}"#)
    #expect(SecretMask.maskQueries("curl -F 'file=@<path>' 'https://a.test/u?s=1'") == "curl -F 'file=@<path>' 'https://a.test/u?***'")
    #expect(SecretMask.maskQueries("Wie geht das?") == "Wie geht das?")
}

/// „Erkenne …“: losgelassen, der Server der Spracherkennung arbeitet noch.
@Test func recognizingThenResultErrorOrEsc() {
    let recognizing: [IslandEvent] = [.pttShow, .pttRecognizing]
    #expect(state(after: recognizing).mode == .recognizing(transcript: ""))
    #expect(state(after: recognizing + [.pttFinish(text: "hallo")]).mode == .working(user: "hallo", status: thinking, text: ""))
    #expect(state(after: recognizing + [.pttFinish(text: " ")]).mode == .idle)
    #expect(state(after: recognizing + [.speechFailed("Spracherkennung: h ist nicht erreichbar.")]).mode
        == .error(message: "Spracherkennung: h ist nicht erreichbar."))
    #expect(state(after: recognizing + [.dismiss]).mode == .idle)
    // Sprechtaste nur angetippt (⌥+Taste): die Erkennung läuft weiter, ihr Ergebnis kommt noch an.
    #expect(state(after: recognizing + [.pttDiscard]).mode == .recognizing(transcript: ""))
    #expect(state(after: recognizing + [.pttDiscard, .pttFinish(text: "hallo")]).mode == .working(user: "hallo", status: thinking, text: ""))
    // Wieder gesprochen: zurück ins Zuhören.
    #expect(state(after: recognizing + [.pttShow]).mode == .listening(transcript: ""))
    // Ohne Zuhören davor nichts.
    #expect(state(after: [.pttRecognizing]).mode == .idle)
}

@Test func recognizingAnswerToConfirmAndCoveredAnswer() {
    let asked = working + [.confirmAsked("Ticket anlegen?"), .pttShow, .pttRecognizing]
    #expect(state(after: asked).mode == .recognizing(transcript: ""))
    #expect(state(after: asked + [.pttFinish(text: "")]).mode == .confirm(user: "hallo", card: "Ticket anlegen?"))
    #expect(state(after: asked + [.confirmResolved]).mode == .working(user: "hallo", status: thinking, text: ""))
    #expect(state(after: asked + [.dismiss]).mode == .confirm(user: "hallo", card: "Ticket anlegen?"))
    #expect(state(after: asked + [.agent(.cancelled)]).mode == .idle)
    let covered = working + [.agent(.finished(text: "Fertig.")), .pttShow, .pttRecognizing, .pttFinish(text: "")]
    #expect(state(after: covered).mode == .answer(user: "hallo", text: "Fertig."))
}

/// Vorlesen gescheitert: unter der noch sichtbaren Antwort, sonst als Fehler in der ruhenden Insel; während Neues läuft, nicht.
@Test func readAloudFailureShowsUnderTheAnswerOrAsError() {
    let failed = IslandEvent.readAloudFailed("Vorlesen: kokoro.local:8880 ist nicht erreichbar.")
    let answered = working + [.agent(.finished(text: "Fertig."))]
    #expect(state(after: answered + [failed]).mode
        == .answer(user: "hallo", text: "Fertig.", notice: "Vorlesen: kokoro.local:8880 ist nicht erreichbar."))
    // Ein späterer Satz scheitert erst, nachdem die Antwort weg ist.
    #expect(state(after: answered + [.timeout, failed]).mode == .error(message: "Vorlesen: kokoro.local:8880 ist nicht erreichbar."))
    #expect(state(after: answered + [failed, .timeout]).mode == .idle)
    // Zuhören, Erkennen, neuer Zug, Rückfrage und ein angezeigter Fehler bleiben.
    for events in [answered + [.pttShow], answered + [.pttShow, .pttRecognizing], answered + [.pttShow, .pttFinish(text: "weiter")],
                   working + [.confirmAsked("Senden?")], working + [.agent(.failed(message: "m"))]] {
        #expect(state(after: events + [failed]) == state(after: events))
    }
    // Wird die Antwort mit Hinweis vom Zuhören verdeckt und das verworfen, kommt sie samt Hinweis wieder.
    #expect(state(after: answered + [failed, .pttShow, .pttDiscard]).mode
        == .answer(user: "hallo", text: "Fertig.", notice: "Vorlesen: kokoro.local:8880 ist nicht erreichbar."))
}

/// Meldung einer Wache: nur in der ruhenden Insel (die App hält sie sonst zurück); Sprechtaste verdeckt sie wie eine Antwort,
/// Esc und Zeitablauf schließen sie. Wachen prüfen nur außerhalb eines Nutzer-Zugs.
@Test func watchNoticeOnlyWhenIdle() {
    let notice = IslandEvent.watchNotice(id: "w1", title: "Wasser", text: "Zeit für ein Glas Wasser.")
    let shown = IslandMode.watch(id: "w1", title: "Wasser", text: "Zeit für ein Glas Wasser.")
    #expect(state(after: [notice]).mode == shown)
    for events in [working, working + [.confirmAsked("Senden?")], [.pttShow], working + [.agent(.finished(text: "Fertig."))]] {
        #expect(state(after: events + [notice]) == state(after: events))
    }
    #expect(state(after: [notice, .pttShow, .pttFinish(text: "")]).mode == shown)
    #expect(state(after: [notice, .pttShow, .pttFinish(text: "ja, leg das Ticket an")]).mode
        == .working(user: "ja, leg das Ticket an", status: thinking, text: ""))
    #expect(state(after: [notice, .dismiss]).mode == .idle)
    #expect(state(after: [notice, .timeout]).mode == .idle)
    #expect(IslandMode.listening(transcript: "").isUserTurn && IslandMode.recognizing(transcript: "").isUserTurn)
    #expect(IslandMode.working(user: "", status: "", text: "").isUserTurn && IslandMode.confirm(user: "", card: "").isUserTurn)
    #expect(!IslandMode.idle.isUserTurn && !shown.isUserTurn && !IslandMode.answer(user: "", text: "").isUserTurn)
}

/// Losgelassen: das Mitgeschriebene bleibt beim Erkennen stehen, bis das Ergebnis kommt.
@Test func recognizingKeepsTheTranscript() {
    let heard = LiveTranscript(stable: "mach ein", volatile: " Ticket")
    #expect(state(after: [.pttShow, .transcript(heard), .pttRecognizing]).mode == .recognizing(transcript: heard))
    #expect(state(after: [.pttShow, .transcript(heard)]).mode == .listening(transcript: heard))
}

/// Vorschau eines Screenshots: nur beim Arbeiten, der Modus bleibt; sie endet nach ihrer Zeit (`previewEnded`) oder mit dem
/// nächsten sichtbaren Ereignis (jede Änderung des Modus).
@Test func screenshotPreviewWhileWorking() {
    let jpeg = Data([0xFF, 0xD8, 1])
    let looked: [IslandEvent] = working + [.agent(.toolStarted(name: "screenshot", summary: "Schaue auf den Bildschirm")),
                                           .agent(.toolFinished(name: "screenshot", ok: true)), .agent(.screenshot(preview: jpeg))]
    let shown = state(after: looked)
    #expect(shown.preview == jpeg)
    #expect(shown.mode == .working(user: "hallo", status: "Schaue auf den Bildschirm", text: ""))
    #expect(shown != state(after: Array(looked.dropLast())))
    #expect(state(after: looked + [.previewEnded]).preview == nil)
    #expect(state(after: looked + [.previewEnded]).mode == shown.mode)
    for next: IslandEvent in [.agent(.textDelta("Ich sehe")), .agent(.toolStarted(name: "open", summary: "Öffne Mail")),
                              .agent(.status("Lade Modell …")), .agent(.guarded(claim: "x")), .agent(.finished(text: "Fertig.")),
                              .agent(.failed(message: "kaputt")), .agent(.cancelled), .confirmAsked("Senden?"), .pttShow] {
        #expect(state(after: looked + [next]).preview == nil)
    }
    // Ereignisse, die nichts ändern, lassen sie stehen.
    #expect(state(after: looked + [.agent(.toolFinished(name: "screenshot", ok: true)), .notice("x"), .timeout]).preview == jpeg)
    // Nur während eines Zugs, der arbeitet.
    for events in [[], [.pttShow], working + [.confirmAsked("Senden?")], working + [.agent(.finished(text: "Fertig."))]] as [[IslandEvent]] {
        #expect(state(after: events + [.agent(.screenshot(preview: jpeg))]) == state(after: events))
    }
}
