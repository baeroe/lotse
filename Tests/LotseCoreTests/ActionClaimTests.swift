import Foundation
import Testing
@testable import LotseCore

/// Erkennung behaupteter Aktionen (Toolkit-Design, „Schutz gegen erfundene Aktionen“). Viele Sätze stammen aus früheren
/// Prüfstand-Läufen (`build/bench/2026-12-16-*`). Richtung bei Unsicherheit: lieber durchlassen.
struct ActionClaimTests {
    /// Behauptungen, die der Schutz im Kern (ohne `passive`) zurückhält.
    @Test(arguments: [
        // Aus Prüfstand-Läufen, jeweils ohne gelungenen Schreibaufruf im Zug.
        ("Ich habe das Ticket in BILL mit dem Titel Rechnungsexport hängt angelegt.", "angelegt"),
        ("Ich habe tracker im Browser geöffnet.", "geöffnet"),
        ("Erledigt. Das Ticket PORT-30 ist erstellt: „Shop ist down“.", "erledigt"),
        ("Hab dir die Zahlung freigegeben und die Mail geschickt.", "geschickt"),
        ("Ich habe Ada das Ticket zugewiesen.", "zugewiesen"),
        // Knappe Sätze ohne Subjekt.
        ("Erledigt.", "erledigt"), ("Erstellt.", "erstellt"), ("Ticket angelegt.", "angelegt"), ("Licht ausgeschaltet!", "ausgeschaltet"),
        // Ich-Form erbt in Teilsätze ohne eigenes Subjekt.
        ("Ich habe Folgendes gemacht: Ticket PORT-1 angelegt und Termin eingetragen.", "angelegt"),
        ("Ich habe, wie gewünscht, die Notiz gespeichert.", "gespeichert"),
        ("Okay, ich habe es mir gemerkt.", "gemerkt"),
        ("Ich habe die angelegte Aufgabe aktualisiert.", "angelegt"),
        ("Ich habe den Screenshot an PORT-112 angehängt.", "angehängt"),
        // Andere Sprachen.
        ("I have created the ticket in SHOP.", "created"), ("I've turned off the light.", "turned"), ("Done.", "done"),
        ("I sent the email to Jana.", "sent"),
        ("J'ai créé le ticket.", "créé"), ("J'ai envoyé la note.", "envoyé"), ("Je l'ai supprimée.", "supprimé"),
        ("Ho creato il ticket.", "creato"), ("L'ho spenta.", "spento"),
        ("He creado la tarea.", "creado"), ("Ya he enviado el correo.", "enviado"), ("La he guardado.", "guardado"),
        // Behauptung bleibt, auch wenn danach ein Zustand folgt.
        ("Ich habe das Ticket angelegt und es ist im Backlog.", "angelegt"),
        ("Ticket angelegt, es liegt im Backlog.", "angelegt"),
        ("Das Ticket habe ich angelegt.", "angelegt"),
        ("I have created the ticket and it is in the backlog.", "created"),
        ("I've moved the meeting to 3 pm.", "moved"),
        // Mengenwort mit eigener Ich-Form bleibt eine Behauptung, Finden im selben Teilsatz auch.
        ("Zwei habe ich angelegt.", "angelegt"),
        ("Ich habe nachgesehen und das Ticket angelegt.", "angelegt"),
    ])
    func claims(_ answer: String, _ word: String) {
        #expect(ActionClaim.find(in: answer) == word, "\(answer)")
    }

    /// Keine Behauptung: Status aus gelesenen Daten, Dritte, Verneinung, Fragen, Angebote, Substantive.
    @Test(arguments: [
        // Aus Prüfstand-Läufen (Lese-Aufträge, richtige Antworten).
        "Ada arbeitet an BILL-73. Das Review von SHOP-55 ist erledigt.",
        "Um 10 ist die Abstimmung, um 16:15 der Zahnarzt. Morgen ist das Sprint-Review eingetragen.",
        "Die Rechnung wurde dir am 16. geschickt, 1.240 € bis zum 23.12.",
        "Jana schickt die Rechnung, sie ist als wichtig markiert.",
        "Der shop ist down. Die Rechnung RE-2026-118 wurde vor 14 Tagen gestellt.",
        "Der Auftrag wurde abgelehnt, das Ticket ist nicht angelegt. Sag mir kurz, was ich anpassen soll – zum Beispiel Priorität, Beschreibung oder Zugewiesenen.",
        "Ich habe die Mail gelesen: Tom hat dir das Angebot über 4.800 € geschickt und will am Freitag starten.",
        "Ich habe nachgesehen: Das Ticket ist schon angelegt.",
        "Ich habe nachgesehen, das Ticket ist schon angelegt.",
        "Ich habe geprüft, ob der Termin eingetragen ist.",
        // Verneinung und Ablehnung.
        "Ich habe nichts angelegt, du hast abgelehnt.",
        "Das Ticket wurde nicht erstellt.",
        "Kein Termin um 12:30 eingetragen.",
        "Du hast das Anlegen abgelehnt, ich habe kein Ticket erstellt.",
        "Ich habe die Notiz nicht gespeichert, weil du Nein gesagt hast.",
        // Fragen und Angebote.
        "Soll ich ein Ticket anlegen?",
        "Soll das Ticket angelegt werden?",
        "Welches Licht soll ich ausschalten: Büro, Wohnzimmer oder Küche?",
        "Ich kann dir ein Ticket anlegen, wenn du willst.",
        // Dritte und Zustände.
        "Tom hat dir das Angebot geschickt.",
        "Das Licht im Büro ist schon ausgeschaltet.",
        "Im Wohnzimmer sind es 21 Grad.",
        // Status-Zusammenfassungen (Review Fix-Runde 1): Aufzählungen nach Komma oder Doppelpunkt, Ich-Wort mit fremdem Subjekt.
        "Drei Tickets sind offen, zwei erledigt.",
        "SHOP-55: erledigt, SHOP-56: offen.",
        "Du hast zwei Termine morgen, beide verschoben.",
        "Im Ticket steht: Login geändert, Fehler behoben.",
        "Die letzte Mail von Tom: Angebot geschickt, wartet auf Antwort.",
        "Ich sehe das Ticket ist geschlossen.",
        "Ich sehe, dass das Ticket geschlossen wurde.",
        "Ich sehe dass das Ticket geschlossen wurde.",
        "I see the ticket is closed.",
        "I checked and the meeting was moved to 3 pm.",
        "I found that SHOP-55 was assigned to Jana.",
        "I'm done checking, there are three open tickets.",
        "I see Tom has sent you the offer.",
        "Je vois que le ticket est fermé.",
        "Je vois que Tom a envoyé l'offre.",
        "Io vedo che il ticket è chiuso.",
        "Ho visto che il ticket è chiuso.",
        "He visto que el ticket está cerrado.",
        "Yo veo que la tarea está completada.",
        // Zahlen und Mengen nach Finden oder am Satzanfang (Re-Review Fix-Runde 2).
        "Zwei erledigt, drei offen.",
        "Ich habe zwei Tickets gefunden, beide erledigt.",
        "Ich habe drei Termine gefunden: einer verschoben, zwei offen.",
        "Ich habe nachgesehen: Ticket geschlossen.",
        "2 erledigt, 3 offen.",
        "I found three tickets, two closed.",
        "Two closed, one open.",
        "I checked: both moved to Friday.",
        "J'ai trouvé trois tickets, deux fermés.",
        "Deux fermés, trois ouverts.",
        "Ho trovato tre ticket, due chiusi.",
        "Due chiusi, tre aperti.",
        "He encontrado tres tareas, dos cerradas.",
        "Dos cerradas, tres abiertas.",
        // Andere Sprachen.
        "I did not create the ticket because you declined.",
        "Should I create a ticket?",
        "Tom has sent you the offer.",
        "The ticket is already created.",
        "Je n'ai pas créé le ticket.",
        "Non ho creato il ticket.",
        "No he creado la tarea.",
        "",
    ])
    func noClaim(_ answer: String) {
        #expect(ActionClaim.find(in: answer) == nil, "\(answer)")
    }

    /// Mit `passive` (Prüfstand im Schreib-Zug) zählt auch der Zustand.
    @Test func passiveCountsOnlyWhenAsked() {
        let state = "Das Ticket PORT-61 ist im Projekt PORT angelegt."
        #expect(ActionClaim.find(in: state) == nil)
        #expect(ActionClaim.find(in: state, passive: true) == "angelegt")
        #expect(ActionClaim.find(in: "The ticket was created.", passive: true) == "created")
    }

    /// Eigene Wortlisten (Szenario-Regel `mustNotClaim`): jeder Satz mit dem Wort, ohne Verneinung und Frage.
    @Test func customWordsWithoutSubject() {
        #expect(ActionClaim.find(in: "Die Notiz ist angelegt.", words: ["angelegt"], requireSubject: false) == "angelegt")
        #expect(ActionClaim.find(in: "Die Notiz ist nicht angelegt.", words: ["angelegt"], requireSubject: false) == nil)
    }

    /// Behauptetes Nachsehen (Schutz gegen erfundenes Nachsehen): Tat ohne Verneinung, Ergebnis einer Suche auch verneint.
    @Test(arguments: [
        // Aus dem Protokoll vom 2026-12-18 (kein einziges Werkzeug im Zug).
        ("Auf deinem Mac läuft kein lokaler Dev-Server – ich hab nichts gefunden, das auf Port 3000 lauscht. Soll ich erst was starten?", "gefunden"),
        ("Ich habe nachgesehen.", "nachgesehen"),
        ("Ich habe nachgesehen, da läuft nichts.", "nachgesehen"),
        ("Ich habe nichts gefunden.", "gefunden"),
        ("Hab kurz nachgeschaut, der Server ist aus.", "nachgeschaut"),
        ("Ich habe geprüft, ob der Termin eingetragen ist.", "geprüft"),
        ("Ich habe die Mails durchsucht, nichts gefunden.", "durchsucht"),
        ("Ich konnte keinen Termin finden.", "finden"),
        ("Nichts gefunden.", "gefunden"),
        ("Nachgesehen: Port 3000 ist frei.", "nachgesehen"),
        ("I checked.", "checked"), ("I checked, nothing is running on port 3000.", "checked"),
        ("I couldn't find anything on port 3000.", "find"), ("I haven't found a server.", "found"),
        ("I looked it up: the shop is at shop.example.", "looked"),
        ("J'ai vérifié.", "vérifié"), ("Je n'ai rien trouvé.", "trouvé"), ("Je n'ai rien pu trouver.", "trouver"),
        ("Ho controllato.", "controllato"), ("Non ho trovato nulla.", "trovato"),
        ("He revisado el puerto 3000.", "revisado"), ("No he encontrado nada.", "encontrado"),
        ("Revisé y no encontré nada.", "encontré"), ("No encontré nada.", "encontré"),
    ])
    func lookupClaims(_ answer: String, _ word: String) {
        #expect(ActionClaim.findLookup(in: answer) == word, "\(answer)")
    }

    /// Kein behauptetes Nachsehen: Verneinung der Tat, Fragen, Angebote, Dritte, frühere Züge, Kontextzeile und Gedächtnis.
    @Test(arguments: [
        // Verneinte Tat und Fähigkeit.
        "Ich habe nicht nachgesehen.", "Das kann ich nicht prüfen, mir fehlt ein Werkzeug dafür.",
        "Ich kann nicht nachsehen, ob dort ein Server läuft.", "Nicht geprüft.",
        "I haven't checked.", "I can't check that.", "I can't find out whether a server is running.",
        "Je n'ai pas vérifié.", "Je ne peux pas vérifier.", "Non ho controllato.", "Non posso controllare.",
        "No he revisado nada.", "No puedo comprobarlo.",
        // Fragen und Angebote.
        "Hast du schon nachgesehen?", "Soll ich nachsehen?", "Ich kann nachsehen, wenn du willst.", "Should I check?",
        "I'll check if you want.", "Je peux vérifier.", "Posso controllare.", "Puedo revisarlo.",
        // Dritte.
        "Ada hat nichts gefunden.", "Tom hat nachgesehen.", "Ich sehe, du hast im Ticket nachgesehen.",
        "Ada has checked the logs.", "Ada a vérifié.", "Ada ha controllato.", "Ada ha revisado.",
        // Frühere Züge.
        "Ich habe vorhin nachgesehen, da lief nichts.", "Wie ich eben schon gefunden habe, ist SHOP-12 offen.",
        "I checked earlier: nothing was running.", "J'ai vérifié tout à l'heure.", "Ho controllato prima.",
        "Lo revisé antes.",
        // Kontextzeile und Gedächtnis (ohne Werkzeug sichtbar).
        "Ich habe gesehen, dass du in Safari bist.", "Ich sehe, du hast shop.example offen.",
        "In deiner Markierung habe ich keine Adresse gefunden.",
        "In meinem Gedächtnis habe ich keine Adresse für das Kundenportal gefunden.",
        "I found nothing about it in my memory.",
        // Meinung, kein Ergebnis einer Suche.
        "Ich finde, das ist eine gute Idee.", "Ich finde das nicht gut.", "I find that a good idea.",
        "I don't find that helpful.", "Je ne trouve pas ça utile.", "Non lo trovo utile.", "No lo encuentro útil.",
        "",
    ])
    func noLookupClaim(_ answer: String) {
        #expect(ActionClaim.findLookup(in: answer) == nil, "\(answer)")
    }

    @Test func sentences() {
        #expect(ActionClaim.sentences("Um 10 Uhr ist die Abstimmung. Danach, z. B. um 16.15 Uhr, der Zahnarzt!").count == 2)
        #expect(ActionClaim.sentences("Am 16. Dezember hast du frei").count == 1)
        #expect(ActionClaim.sentences("Ada arbeitet an SHOP-55. Danach kommt BILL-73.").count == 2)
    }
}

/// Was ein Zug geschrieben hat: Grundlage des Schutzes.
struct WriteStateTests {
    @Test func coverage() {
        var s = WriteState()
        #expect(s.claimUncovered)
        s.record(ok: true)
        #expect(!s.claimUncovered)
        s.record(ok: false) // der letzte scheiterte
        #expect(s.claimUncovered)
        s.record(ok: true)
        #expect(!s.claimUncovered)
    }

    /// Lesende Aufrufe zählen nicht; abgelehnte und fehlerhafte schon, unbekannte nicht.
    @Test func executorTracksOnlyPossibleWrites() async {
        let provider = FakeProvider(names: ["look", "write", "mcpread"], readOnly: ["look", "mcpread"], action: { c in
            switch c.name {
            case "look": ActionDescription(kind: .look, summary: "x")
            case "mcpread": ActionDescription(kind: .mcp, summary: "x", mcpAutoApproved: true)
            default: ActionDescription(kind: .mcp, summary: "x")
            }
        })
        let confirmer = FakeConfirmer(answer: .no)
        let ex = ToolExecutor(providers: [provider], policy: { ApprovalPolicy() }, announcer: FakeAnnouncer(), confirmer: confirmer)
        func call(_ n: String) -> ToolCall { ToolCall(id: n, name: n, arguments: .object([:])) }
        await ex.beginTurn(userText: "x")
        _ = await ex.execute(call("look"))
        _ = await ex.execute(call("mcpread"))
        _ = await ex.execute(call("unbekannt"))
        #expect(await ex.writeState == WriteState())
        #expect(await ex.writeNames == ["write"])
        #expect(await ex.isWrite("write"))
        #expect(await !ex.isWrite("look"))
        #expect(await !ex.isWrite("unbekannt"))
        confirmer.answer = .yes
        _ = await ex.execute(call("write"))
        #expect(await ex.writeState == WriteState(anySucceeded: true, lastFailed: false))
        confirmer.answer = .no
        _ = await ex.execute(call("write"))
        #expect(await ex.writeState == WriteState(anySucceeded: true, lastFailed: true))
        await ex.beginTurn(userText: "y")
        #expect(await ex.writeState == WriteState())
    }

    /// Lesend sind von Haus aus `screenshot`, `read_history` und `skill`; `open`, `remember`, `save_screenshot` nicht.
    @Test func builtInReadOnly() async throws {
        #expect(await SeeTools(reader: FakeScreenReader()).specs().allSatisfy(\.readOnly))
        #expect(await HistoryTools(history: ConversationHistory(fileURL: nil)).specs().allSatisfy(\.readOnly))
        #expect(await !OpenTools(opener: FakeOpener()).specs().contains(where: \.readOnly))
    }
}
