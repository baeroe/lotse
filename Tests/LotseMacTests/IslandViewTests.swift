import Foundation
import LotseCore
import SwiftUI
import Testing
@testable import LotseMac

@Suite struct IslandViewTests {
    let card = ConfirmCard(title: "Senden?", detail: "mail_send · Grund", fields: [.init("to", "ada@example.com")])

    @Test func paletteFollowsScheme() {
        #expect(IslandPalette.forScheme(.dark).isDark)
        #expect(!IslandPalette.forScheme(.light).isDark)
        #expect(IslandPalette.forScheme(.dark).accent == IslandPalette.hex(0xA6E8D0))
        #expect(IslandPalette.forScheme(.light).accent == IslandPalette.hex(0x1C6A4E))
    }

    /// Größen aus dem Entwurf: groß beim Zuhören und Erkennen, mittel sonst, Punkt in Ruhe; bei offener Rückfrage bleibt er mittel.
    @Test func indicatorRadiusPerState() {
        #expect(IslandView.radius(for: .idle, pending: false) == 4)
        #expect(IslandView.radius(for: .listening(transcript: ""), pending: false) == 34)
        #expect(IslandView.radius(for: .recognizing(transcript: "x"), pending: false) == 34)
        #expect(IslandView.radius(for: .listening(transcript: ""), pending: true) == 24)
        #expect(IslandView.radius(for: .working(user: "", status: "", text: ""), pending: false) == 24)
        #expect(IslandView.radius(for: .answer(user: "", text: "x"), pending: false) == 24)
        // Blase 12 pt unter dem Indikator, der 6 pt unter der Menüleiste beginnt.
        #expect(IslandView.bubbleTop(bar: 38, radius: 24) == 38 + 6 + 48 + 12)
    }

    @Test func voiceOverLabelsPerState() {
        #expect(IslandView.voiceOverLabel(for: .idle, key: "⌥ rechts") == nil)
        #expect(IslandView.voiceOverLabel(for: .listening(transcript: ""), key: "") == "Lotse hört zu")
        #expect(IslandView.voiceOverLabel(for: .listening(transcript: LiveTranscript(stable: "Öffne", volatile: " Mail")), key: "")
            == "Lotse hört zu: Öffne Mail")
        #expect(IslandView.voiceOverLabel(for: .working(user: "", status: "Suche in Mail …", text: ""), key: "") == "Suche in Mail …")
        #expect(IslandView.voiceOverLabel(for: .working(user: "Such Ada", status: "Suche in Mail …", text: "Ich  suche\n"), key: "")
            == "Such Ada\nIch suche")
        #expect(IslandView.voiceOverLabel(for: .confirm(user: "x", card: card), key: "⌥ rechts")
            == "\(card.plain)\n⌥ rechts halten und ja sagen, oder Escape zum Abbrechen")
        #expect(IslandView.voiceOverLabel(for: .listening(transcript: "Ja"), pending: card, key: "") == "\(card.plain)\nJa")
        #expect(IslandView.voiceOverLabel(for: .answer(user: "Schick ab", text: "Erledigt."), key: "", cloud: "Anthropic")
            == "Schick ab\nCloud · Anthropic\nErledigt.")
        #expect(IslandView.voiceOverLabel(for: .answer(user: "", text: "Erledigt.", notice: "Vorlesen: x ist nicht erreichbar."), key: "")
            == "Erledigt.\nVorlesen: x ist nicht erreichbar.")
        #expect(IslandView.voiceOverLabel(for: .error(message: "Kein Mikrofon."), key: "") == "Kein Mikrofon.")
        #expect(IslandView.voiceOverLabel(for: .watch(id: "w1", title: "Mail", text: "Da."), key: "") == "Wache „Mail“\nDa.")
        #expect(IslandView.voiceOverLabel(for: .idle, key: "", level: .bypass) == "Lotse: Bypass, ohne Rückfragen")
    }

    /// Der Hinweis gehört nur zur Ruhe; auf „Normal" bleibt der Punkt wie er ist.
    @Test func idleHintOnlyForBypassLevels() {
        #expect(IslandView.idleHint(mode: .idle, level: .auto) == nil && IslandView.idleHint(mode: .idle, level: .askAll) == nil)
        #expect(IslandView.idleHint(mode: .idle, level: .bypass) == .bypass)
        #expect(IslandView.idleHint(mode: .answer(user: "", text: "x"), level: .bypass) == nil)
    }

    /// Blase nur mit Text (Entwurf `render`): Ruhe und Zuhören ohne Worte ohne Blase.
    @Test func bubbleOnlyWithText() {
        #expect(BubbleModel.make(mode: .idle, pending: nil, cloud: nil) == nil)
        #expect(BubbleModel.make(mode: .listening(transcript: ""), pending: nil, cloud: nil) == nil)
        let heard = BubbleModel.make(mode: .listening(transcript: LiveTranscript(stable: "Schau", volatile: " dir")), pending: nil, cloud: nil)
        #expect(heard?.transcript == LiveTranscript(stable: "Schau", volatile: " dir"))
        #expect(heard?.meta == "")
    }

    @Test func bubblePerState() {
        let working = BubbleModel.make(mode: .working(user: "mach ein Ticket", status: "Denke nach …", text: ""), pending: nil, cloud: nil)
        #expect(working?.meta == "mach ein Ticket")
        #expect(working?.esc == true)
        #expect(working?.status == "Denke nach …")
        #expect(working?.answer == nil)
        // Laufender Text eines Schritts bricht um wie eine Antwort, statt in einer Zeile zu laufen.
        let streaming = BubbleModel.make(mode: .working(user: "u", status: "Denke nach …", text: "Ich lege\nan "), pending: nil, cloud: nil)
        #expect(streaming?.answer == "Ich lege\nan")
        #expect(streaming?.status == nil)

        let confirm = BubbleModel.make(mode: .confirm(user: "u", card: card), pending: nil, cloud: nil)
        #expect(confirm?.card == card)
        #expect(confirm?.hints == true)
        // Per Sprache antworten: Karte bleibt, unten das Gesagte statt der Tasten.
        let reply = BubbleModel.make(mode: .listening(transcript: "Ja"), pending: (user: "u", card: card), cloud: nil)
        #expect(reply?.card == card)
        #expect(reply?.reply == "Ja")
        #expect(reply?.hints == false)
        #expect(reply?.transcript == nil)

        let answer = BubbleModel.make(mode: .answer(user: "u", text: "Erledigt.", notice: "n"), pending: nil, cloud: "Anthropic")
        #expect(answer?.answer == "Erledigt.")
        #expect(answer?.cloud == "Anthropic")
        #expect(answer?.notice == "n")
        #expect(BubbleModel.make(mode: .error(message: "kaputt"), pending: nil, cloud: nil)?.alert == "kaputt")
        let watch = BubbleModel.make(mode: .watch(id: "w1", title: "Mail", text: "Da."), pending: nil, cloud: nil)
        #expect(watch?.action == BubbleAction(id: "w1", title: "Stopp"))
        let notice = BubbleModel.make(mode: .notice(id: "n1", title: "claude · lotse", text: "fertig", link: true, urgent: false), pending: nil, cloud: nil)
        #expect(notice?.meta == "claude · lotse" && notice?.answer == "fertig" && notice?.action == BubbleAction(id: "n1", title: "Öffnen"))
        let plain = BubbleModel.make(mode: .notice(id: "n2", title: "ntfy", text: "ok", link: false, urgent: false), pending: nil, cloud: nil)
        #expect(plain?.action == nil)
        #expect(watch?.meta == "Wache „Mail“")
        #expect(watch?.answer == "Da.")
    }

    /// Vorschau eines Screenshots unter der Statuszeile, nur beim Arbeiten.
    @Test func bubbleShowsScreenshotPreviewWhileWorking() {
        let jpeg = Data([0xFF, 0xD8])
        let looking = BubbleModel.make(mode: .working(user: "u", status: "Schaue auf den Bildschirm", text: ""), pending: nil, cloud: nil, preview: jpeg)
        #expect(looking?.preview == jpeg && looking?.status == "Schaue auf den Bildschirm")
        #expect(BubbleModel.make(mode: .working(user: "u", status: "s", text: ""), pending: nil, cloud: nil)?.preview == nil)
        #expect(BubbleModel.make(mode: .answer(user: "u", text: "Fertig."), pending: nil, cloud: nil, preview: jpeg)?.preview == nil)
    }

    /// Echte Textmessung: kurz bleibt 15 pt, lang schrumpft, sehr lang wird gekürzt; die Blase bleibt unter 280 pt.
    @Test func answerFitsWithRealMeasurement() {
        func fit(_ text: String) -> AnswerFit.Result? {
            BubbleMetrics.fit(BubbleModel.make(mode: .answer(user: "Was steht heute an?", text: text), pending: nil, cloud: nil)!)
        }
        let sentence = "Heute hast du drei Termine und zwei neue Mails, dazu vier offene Tickets in SHOP. "
        let short = fit("Erledigt.")
        #expect(short?.font == 15)
        #expect(short?.isCut == false)
        let long = fit(String(repeating: sentence, count: 9))
        #expect(long != nil && long!.font < 15)
        #expect(long?.isCut == false)
        let huge = fit(String(repeating: sentence, count: 30))
        #expect(huge?.font == 12)
        #expect(huge?.isCut == true)
        let lines = Double(huge?.lines ?? 0)
        #expect(lines > 5 && 12 + 14 + 16 + 6 + lines * 17 + 16 + 6 <= 280.5)
    }

    @Test func textMeasurementWraps() {
        #expect(IslandText.lines("kurz", size: 15, width: 388) == 1)
        #expect(IslandText.lines(String(repeating: "lang ", count: 60), size: 15, width: 388) > 3)
        #expect(IslandText.lines("eins\nzwei", size: 15, width: 388) == 2)
    }

    /// Menüleisten-Zeichen: Vorlagenbild in 18 pt.
    @Test func statusIconIsTemplate() {
        let image = StatusIcon.image()
        #expect(image.isTemplate)
        #expect(image.size == NSSize(width: 18, height: 18))
    }

    /// Dringende Meldungen offen: Punkt oben rechts (deckend), sonst bleibt die Ecke frei.
    @Test func statusIconBadge() throws {
        func alpha(_ badge: Bool) throws -> CGFloat {
            let image = StatusIcon.image(badge: badge)
            let tiff = try #require(image.tiffRepresentation)
            let rep = try #require(NSBitmapImageRep(data: tiff))
            return try #require(rep.colorAt(x: Int(rep.size.width) - 3, y: 3)).alphaComponent
        }
        #expect(try alpha(true) > 0.9 && alpha(false) < 0.1)
        #expect(StatusIcon.image(badge: true).accessibilityDescription == "Lotse, dringende Meldungen")
    }

    @Test func noticeVoiceOver() {
        #expect(IslandView.voiceOverLabel(for: .notice(id: "n1", title: "claude · lotse", text: "fertig", link: false, urgent: false), key: "")
            == "claude · lotse\nfertig")
    }
}

@Suite struct IslandPillsTests {
    func session(_ id: String, _ state: AgentSession.State = .working) -> AgentSession {
        AgentSession(id: id, agent: "claude", name: id, folder: nil, state: state, changed: Date(), sources: [.hook])
    }

    /// Beim Zuhören stehen sie, beim Loslassen gehen sie mit der Aufnahme; ausgeschaltet oder ohne Sitzungen nie.
    @Test func pillsFollowListening() {
        let m = IslandModel()
        var seen: [Bool] = []
        m.pillObservers.append { seen.append($0) }
        m.send(.pttShow)
        #expect(!m.showsPills)  // keine Sitzungen
        m.sessions = [session("a")]
        #expect(m.showsPills)
        m.pillsEnabled = false
        #expect(!m.showsPills)
        m.pillsEnabled = true
        m.send(.pttFinish(text: "Hallo"))
        #expect(!m.showsPills)
        #expect(seen == [true, false, true, false])
    }

    /// Kurz angetippt: in Ruhe 3 s (hier kürzer), dann weg; was anderes kommt, beendet es; außerhalb der Ruhe nichts.
    @Test func tapShowsPillsForAWhile() async throws {
        let m = IslandModel()
        m.tapSeconds = 0.05
        m.sessions = [session("a", .waiting)]
        m.tapPills()
        #expect(m.showsPills && m.pillsTapped)
        for _ in 0..<200 where m.pillsTapped { try await Task.sleep(for: .milliseconds(25)) }  // unter Last dauert es länger
        #expect(!m.showsPills && !m.pillsTapped)

        m.tapSeconds = 10
        m.tapPills(hint: "Halte")
        #expect(m.pillHint == "Halte")
        m.send(.noticeArrived(id: "n", title: "t", text: "x", link: false, urgent: false))
        #expect(!m.pillsTapped && m.pillHint == nil && !m.showsPills)
        m.tapPills()
        #expect(!m.pillsTapped)  // nicht über einer Meldung
        m.send(.dismiss)
        m.tapPills()
        m.endTap()
        #expect(!m.showsPills)
    }

    /// Die Vorführung zeigt den Hinweis auch ohne Sitzungen; das Panel erfährt es (Bildschirm wählen).
    @Test func hintWithoutSessions() {
        let m = IslandModel()
        var seen: [Bool] = []
        m.pillObservers.append { seen.append($0) }
        m.tapPills(hint: "Halte die Taste")
        #expect(!m.showsPills && m.pillHint == "Halte die Taste" && seen == [true])
        m.endTap()
        #expect(seen == [true, false])
    }

    /// Pills unter dem Indikator (10 pt Abstand), in Ruhe knapp unter dem Punkt.
    @Test func pillsSitUnderTheFace() {
        #expect(IslandView.pillsTop(bar: 38, radius: 34, idle: false) == 38 + 6 + 68 + 10)
        #expect(IslandView.pillsTop(bar: 38, radius: 4, idle: true) == 38 + 14)
    }
}
