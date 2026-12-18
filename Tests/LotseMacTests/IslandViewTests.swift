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
    }

    /// Menüleisten-Verwalter (Thaw, Ice) erkennen das Zeichen an AXIdentifier bzw. AXDescription: beide bleiben mit und ohne
    /// Punkt gleich, der Zustand steht nur im Wert.
    @Test func statusIconIdentityStaysFixed() {
        let button = NSButton()
        for badge in [false, true, false] {
            StatusIcon.apply(to: button, badge: badge)
            #expect(button.accessibilityIdentifier() == StatusIcon.identifier)
            #expect(button.image?.accessibilityDescription == "Lotse")
            #expect((button.accessibilityValue() as? String) == (badge ? L("Dringende Meldungen") : nil))
        }
    }

    @Test func noticeVoiceOver() {
        #expect(IslandView.voiceOverLabel(for: .notice(id: "n1", title: "claude · lotse", text: "fertig", link: false, urgent: false), key: "")
            == "claude · lotse\nfertig")
    }
}

@Suite struct IslandAttentionTests {
    func session(_ id: String, _ kind: AttentionItem.Kind = .done) -> AttentionItem {
        AttentionItem(id: id, session: "s-\(id)", kind: kind, place: id, since: Date())
    }

    /// Beim Zuhören stehen sie, beim Loslassen gehen sie mit der Aufnahme; ausgeschaltet oder ohne Sitzungen nie.
    @Test func listFollowsListening() {
        let m = IslandModel()
        var seen: [Bool] = []
        m.listObservers.append { seen.append($0) }
        m.send(.pttShow)
        #expect(!m.showsList)  // keine Sitzungen
        m.attention = [session("a")]
        #expect(m.showsList)
        m.listEnabled = false
        #expect(!m.showsList)
        m.listEnabled = true
        m.send(.pttFinish(text: "Hallo"))
        #expect(!m.showsList)
        #expect(seen == [true, false, true, false])
    }

    /// Kurz angetippt: in Ruhe 3 s (hier kürzer), dann weg; was anderes kommt, beendet es; außerhalb der Ruhe nichts.
    @Test func tapShowsListForAWhile() async throws {
        let m = IslandModel()
        m.tapSeconds = 0.05
        m.attention = [session("a", .permission)]
        m.tapList()
        #expect(m.showsList && m.listTapped)
        for _ in 0..<200 where m.listTapped { try await Task.sleep(for: .milliseconds(25)) }  // unter Last dauert es länger
        #expect(!m.showsList && !m.listTapped)

        m.tapSeconds = 10
        m.tapList(hint: "Halte")
        #expect(m.listHint == "Halte")
        m.send(.noticeArrived(id: "n", title: "t", text: "x", link: false, urgent: false))
        #expect(!m.listTapped && m.listHint == nil && !m.showsList)
        m.tapList()
        #expect(!m.listTapped)  // nicht über einer Meldung
        m.send(.dismiss)
        m.tapList()
        m.endTap()
        #expect(!m.showsList)
    }

    /// Die Vorführung zeigt den Hinweis auch ohne Sitzungen; das Panel erfährt es (Bildschirm wählen).
    @Test func hintWithoutSessions() {
        let m = IslandModel()
        var seen: [Bool] = []
        m.listObservers.append { seen.append($0) }
        m.tapList(hint: "Halte die Taste")
        #expect(!m.showsList && m.listHint == "Halte die Taste" && seen == [true])
        m.endTap()
        #expect(seen == [true, false])
    }

    /// Pills unter dem Indikator (10 pt Abstand), in Ruhe knapp unter dem Punkt.
    @Test func listSitsUnderTheFace() {
        #expect(IslandView.listTop(bar: 38, radius: 34, idle: false) == 38 + 6 + 68 + 10)
        #expect(IslandView.listTop(bar: 38, radius: 4, idle: true) == 38 + 14)
    }
}

@Suite struct AttentionPanelModelTests {
    func item(_ id: String, _ kind: AttentionItem.Kind, answers: [AttentionItem.Answer] = []) -> AttentionItem {
        AttentionItem(id: id, session: "s-\(id)", kind: kind, place: id, tool: "Bash", preview: "make", since: Date(), answers: answers)
    }

    /// Pfeile wählen, ↩ springt, Y/N/Zahlen antworten nur, was der Eintrag anbietet, ⌫ hakt ab, Esc schließt.
    @Test func keys() {
        let m = AttentionPanelModel()
        var jumped: [String] = [], answered: [String] = [], dismissed: [String] = [], closed = 0
        m.onJump = { jumped.append($0.id) }
        m.onAnswer = { item, answer in answered.append("\(item.id) \(answer.key)"); return answer == .deny ? "nicht mehr offen" : nil }
        m.onDismiss = { dismissed.append($0.id) }
        m.onClose = { closed += 1 }
        m.items = [item("a1", .permission, answers: [.allow, .deny]), item("a2", .question, answers: [.option(0, "A"), .option(1, "B")]),
                   item("a3", .done)]
        m.handle(.allow)
        m.handle(.up)
        #expect(m.selected == 0 && answered == ["a1 allow"])
        m.handle(.deny)
        #expect(m.message == "nicht mehr offen")
        m.handle(.down)
        #expect(m.message == nil)
        m.handle(.option(1))
        m.handle(.allow)  // Frage: kein Erlauben
        #expect(answered == ["a1 allow", "a1 deny", "a2 2"] && m.message != nil)
        m.handle(.down)
        m.handle(.down)
        #expect(m.selected == 2)
        m.handle(.jump)
        m.handle(.dismiss)
        m.handle(.close)
        #expect(jumped == ["a3"] && dismissed == ["a3"] && closed == 1)
    }

    /// Ändert sich die Liste, bleibt derselbe Eintrag gewählt; fällt er weg, die Stelle.
    @Test func selectionFollowsTheItem() {
        let m = AttentionPanelModel()
        m.items = [item("a1", .permission), item("a2", .error), item("a3", .done)]
        m.select(1)
        m.items = [item("a0", .permission)] + m.items
        #expect(m.current?.id == "a2")
        m.items = [item("a0", .permission), item("a3", .done)]
        #expect(m.selected == 1 && m.current?.id == "a3")
        m.items = []
        #expect(m.current == nil)
        m.handle(.jump)
    }
}
