import Foundation
import os
import Testing
@testable import LotseCore

/// Insel-Entwurf (`docs/design/island/`): Einpassen der Antwort, Indikator-Haltungen, Rückfrage-Karte, Aussehen in den Einstellungen.
@Suite struct IslandDesignTests {
    // MARK: Antwort einpassen

    @Test func answerKeepsLargestFittingStep() {
        // 15 pt passt: Stufe 0.
        #expect(AnswerFit.fit(rest: 60, cutNote: 22) { _ in 100 } == AnswerFit.Result(step: 0))
        // 15 und 14 zu hoch, 13 passt.
        let heights = [300.0, 240, 200, 180]
        let r = AnswerFit.fit(rest: 60, cutNote: 22) { heights[$0] }
        #expect(r.step == 2 && !r.isCut && r.font == 13 && r.lineHeight == 18)
        // Genau an der Grenze (mit halbem Punkt Rundung) passt es noch.
        #expect(AnswerFit.fit(rest: 80, cutNote: 22) { _ in 200.4 }.step == 0)
    }

    @Test func answerCutsToWholeLinesAtSmallestStep() {
        let r = AnswerFit.fit(rest: 60, cutNote: 22) { _ in 1000 }
        #expect(r.step == 3 && r.font == 12 && r.isCut)
        #expect(r.lines == Int((280 - 60 - 22) / 17)) // 11 ganze Zeilen
        // Nie weniger als eine Zeile.
        #expect(AnswerFit.fit(rest: 400, cutNote: 22) { _ in 1000 }.lines == 1)
        #expect(AnswerFit.textWidth == 388)
    }

    // MARK: Indikator

    @Test func poseFollowsMode() {
        #expect(IndicatorPose.of(.idle) == .rest)
        #expect(IndicatorPose.of(.answer(user: "", text: "x")) == .rest)
        #expect(IndicatorPose.of(.listening(transcript: "")) == .listen)
        #expect(IndicatorPose.of(.recognizing(transcript: "")) == .recognize)
        #expect(IndicatorPose.of(.working(user: "", status: "", text: "")) == .work)
        #expect(IndicatorPose.of(.confirm(user: "", card: "?")) == .confirm)
        #expect(IndicatorPose.of(.error(message: "x")) == .error)
        #expect(IndicatorPose.of(.watch(id: "w", title: "t", text: "x")) == .watch)
        #expect(IndicatorPose.confirm.tone == .amber && IndicatorPose.error.tone == .red && IndicatorPose.work.tone == .accent)
    }

    /// Bewegung reduzieren: nur das Zuhören reagiert noch (auf die Stimme), alles andere steht.
    @Test func reduceMotionStopsAllButListening() {
        for pose in [IndicatorPose.recognize, .work, .confirm] {
            #expect(pose.isMoving(reduceMotion: false))
            #expect(!pose.isMoving(reduceMotion: true))
        }
        #expect(IndicatorPose.listen.isMoving(reduceMotion: true))
        for pose in [IndicatorPose.rest, .error, .watch] { #expect(!pose.isMoving(reduceMotion: false)) }
        #expect(IndicatorPose.listen.framesPerSecond == 60 && IndicatorPose.work.framesPerSecond == 30)
    }

    @Test func motionSettlesOnTargetAndToneOverride() {
        var m = IndicatorMotion(settled: .rest, at: 0)
        m.set(.confirm, at: 1)
        #expect(m.needsFrames(at: 1.5, reduceMotion: false, face: false))
        var t = 1.0
        while t < 4 { t += 1.0 / 30; m.step(at: t, dt: 1.0 / 30, level: IndicatorLevel(), reduceMotion: false) }
        #expect(abs(m.values.blink - 1) < 1e-3)
        #expect(abs(m.weight(.confirm) - 1) < 1e-3 && m.weight(.rest) == 0)
        #expect(abs(m.rgb[1][0] - IndicatorTone.amber.rgb[1][0]) < 0.5)
        // Rückfrage offen, wieder am Sprechen: Zuhören in Bernstein.
        m.set(.listen, tone: .amber, at: t)
        #expect(m.toneOverride == .amber)
        // Mit Bewegung reduzieren springt alles sofort.
        var still = IndicatorMotion(settled: .rest, at: 0)
        still.set(.error, at: 0)
        still.step(at: 0.1, dt: 0.1, level: IndicatorLevel(), reduceMotion: true)
        #expect(still.values.broken == 1 && still.still)
        #expect(!still.needsFrames(at: 5, reduceMotion: true, face: true))
    }

    @Test func blinkEveryFewSeconds() {
        #expect(IndicatorMotion.lid(at: 1, still: false) == 1)
        #expect(IndicatorMotion.lid(at: IndicatorMotion.blinkEvery + IndicatorMotion.blinkLength / 2, still: false) < 0.2)
        #expect(IndicatorMotion.lid(at: IndicatorMotion.blinkLength / 2, still: true) == 1)
        #expect(IndicatorMotion.isBlinking(at: 2 * IndicatorMotion.blinkEvery + 0.05))
        #expect(!IndicatorMotion.isBlinking(at: 2))
    }

    @Test func levelRisesFastFallsSlow() {
        var l = IndicatorLevel()
        l.advance(to: 0, rms: 1)
        #expect(l.fast == 0.5) // halber Weg nach oben je Bild
        l.advance(to: IndicatorLevel.frame, rms: 0)
        #expect(abs(l.fast - 0.44) < 1e-9) // 0,5 − 0,12·0,5
        #expect(l.at(1) == 0.5 && l.at(0) == l.fast)
        // Nach einem Hänger höchstens vier Bilder nachholen.
        l.advance(to: 10, rms: 0)
        #expect(l.at(4) == 0.44 || l.at(5) == 0.44)
        #expect(IndicatorLevel.normalized(0.1) > 0.59 && IndicatorLevel.normalized(0.5) == 1 && IndicatorLevel.normalized(-1) == 0)
    }

    // MARK: Rückfrage-Karte

    @Test func confirmCardFromMCPArguments() {
        var action = ActionDescription(kind: .mcp, summary: "MCP tracker: create_item",
                                       text: #"{"title":"Speichern schlägt fehl","project_id":"SHOP","priority":2}"#,
                                       title: "„create_item“ in tracker ausführen")
        action.tool = "tracker_create_item"
        let card = ConfirmCard.make(for: action, reason: "MCP-Tool ohne Freigabe")
        #expect(card.title == "„create_item“ in tracker ausführen?")
        #expect(card.detail == "tracker_create_item · MCP-Tool ohne Freigabe")
        #expect(card.fields == [.init("priority", "2"), .init("project_id", "SHOP"), .init("title", "Speichern schlägt fehl")])
        // Der Klartext (VoiceOver, Selbsttest) bleibt die bisherige Frage.
        #expect(card.plain == ConfirmCard.question(for: action, reason: "MCP-Tool ohne Freigabe"))
    }

    @Test func confirmCardOtherKinds() {
        let script = ConfirmCard.make(for: ActionDescription(kind: .script, summary: "Tool roll-dice", text: "sides: 6\ncount: 2"))
        #expect(script.title == "Tool roll-dice?")
        #expect(script.fields == [.init("sides", "6"), .init("count", "2")])
        let open = ConfirmCard.make(for: ActionDescription(kind: .openURL, summary: "Öffne Adresse", url: "https://example.com/a?b=1"))
        #expect(open.fields == [.init("Ziel", "example.com")])
        let long = String(repeating: "a", count: 400) + "ENDE"
        let remember = ConfirmCard.make(for: ActionDescription(kind: .remember, summary: "Merken", text: long))
        #expect(remember.fields.first?.value.hasSuffix("ENDE") == true)
        #expect((remember.fields.first?.value.count ?? 0) < 320)
        // Kein JSON-Objekt: ein Feld ohne Namen.
        #expect(ConfirmCard.jsonFields("nicht json") == [.init("", "nicht json")])
    }

    // MARK: Einstellungen

    /// Die Insel hat nur noch ein Aussehen (Ringwelle mit Gesicht): ein altes `island`-Feld wird beim Laden übergangen und
    /// beim Speichern nicht mehr geschrieben.
    @Test func oldIslandFieldIsIgnored() throws {
        for json in [#"{"island":{"indicator":"ringband","face":false},"language":"fr"}"#, #"{"island":7,"language":"fr"}"#] {
            let s = try Settings.decode(Data(json.utf8))
            #expect(s.language == "fr")
            let written = try #require(String(data: JSONEncoder().encode(s), encoding: .utf8))
            #expect(!written.contains("island"))
        }
    }
}
