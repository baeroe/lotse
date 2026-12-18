import Foundation

/// Alle Texte zu `~/.lotse`, Umzug und bestätigtem Stand an einer Stelle, übersetzt über den String Catalog (`L`).
public enum ApprovalTexts {
    // MARK: Arten und Zustände

    public static func kindTitle(_ kind: ApprovalKind) -> String {
        switch kind {
        case .instructions: L("Eigene Anweisungen")
        case .mcpServer: L("MCP-Server")
        case .skill: L("Skill")
        case .tool: L("Tool")
        case .settings: L("Einstellungen")
        case .memory: L("Gedächtnis")
        case .words: L("Eigene Wörter")
        }
    }

    /// Was bis zur Bestätigung gilt.
    public static func meanwhile(_ kind: ApprovalKind, isNew: Bool) -> String {
        if kind == .tool {
            return toolRunsCode + " " + (isNew ? L("Bis du zustimmst, ist es nicht aktiv.") : L("Bis du zustimmst, ist es nicht aktiv (auch nicht in der alten Fassung)."))
        }
        if kind.keepsApprovedWhilePending {
            return isNew ? L("Bis du zustimmst, ist es nicht aktiv.") : L("Bis du zustimmst, gilt der bisherige Stand.")
        }
        return isNew ? L("Bis du zustimmst, ist sie nicht aktiv.") : L("Bis du zustimmst, ist sie nicht aktiv (auch nicht in der alten Fassung).")
    }

    public static var statusNew: String { L("neu") }
    public static var statusChanged: String { L("geändert") }
    public static var statusWaiting: String { L("Wartet auf Bestätigung") }
    public static var statusTurnsOn: String { L("wird eingeschaltet") }
    public static var statusCopyMissing: String { L("geändert, bestätigte Fassung fehlt") }
    public static var meanwhileTurnsOn: String { L("Von außen eingeschaltet. Bis du zustimmst, bleibt es aus.") }
    public static var meanwhileCopyMissing: String { L("Die bestätigte Fassung fehlt, darum lässt sich nichts verwerfen. Bis du zustimmst, ist es nicht aktiv.") }
    /// Knopf neben „Wartet auf Bestätigung“ in den Reitern.
    public static var review: String { L("Prüfen …") }
    /// Eintrag in der Menüleiste, nur wenn etwas wartet.
    public static func menuItem(_ count: Int) -> String { L("Änderungen bestätigen (%lld) …", count) }
    public static func statusInvalid(_ reason: String) -> String { L("Nicht bestätigbar: %@", reason) }
    public static var runsCode: String { L("führt Code aus") }
    /// Hinweis im Reiter „Änderungen“ bei Tools (TOOL.md und Skript stehen vollständig im Diff).
    public static var toolRunsCode: String { L("Dieses Tool führt Code auf deinem Mac aus: Lies TOOL.md und das Skript ganz, bevor du zustimmst.") }

    // MARK: Reiter „Änderungen“

    public static var nothingWaiting: String { L("Nichts wartet.") }
    public static func header(_ count: Int) -> String {
        count == 1 ? L("1 Änderung wartet auf deine Bestätigung.") : L("%lld Änderungen warten auf deine Bestätigung.", count)
    }
    public static var explanation: String { L("Von außen geändert (Editor, Skript, anderer Agent). Prüf den Inhalt rechts; schließen heißt „später“.") }
    public static var accept: String { L("Übernehmen") }
    public static var discard: String { L("Verwerfen") }
    public static var reject: String { L("Ablehnen") }
    public static var acceptAll: String { L("Alle übernehmen") }
    public static var acceptAllBlocked: String { L("„Alle übernehmen“ geht nicht, solange etwas Code ausführt: bitte einzeln prüfen.") }
    public static var nothingSelected: String { L("Nichts ausgewählt.") }
    public static func confirmDeleteTitle(_ name: String) -> String { L("„%@“ löschen?", name) }
    public static var confirmDeleteText: String { L("Der Eintrag ist neu; verwerfen heißt, ihn von der Platte zu löschen.") }
    public static var confirmDeleteButton: String { L("Löschen") }
    public static var cancel: String { L("Abbrechen") }
    public static var changedMeanwhile: String { L("Inzwischen erneut geändert. Bitte die neue Fassung prüfen.") }
    public static func failed(_ error: String) -> String { L("Nicht gelungen: %@", error) }

    /// Bestehende Bestätigungen, die im selben Reiter laufen.
    public static var settingsTitle: String { L("Einstellungen") }
    public static let settingsSubtitle = "settings.json"
    public static var settingsMeanwhile: String { L("Bis du zustimmst, gilt der strengere Stand; „Ablehnen“ verwirft die Lockerung.") }
    /// Teil der Frage zu einer settings.json-Lockerung: ein von außen gesetzter Sprach-Endpunkt.
    public static func voiceEndpointQuestion(_ c: VoiceEndpointChange) -> String {
        switch (c.kind, c.plainHTTP) {
        case (.stt, false): L("Spracherkennung schickt Aufnahmen an „%@“", c.host)
        case (.stt, true): L("Spracherkennung schickt Aufnahmen unverschlüsselt an „%@“", c.host)
        case (.tts, false): L("Vorlesen schickt Antworttexte an „%@“", c.host)
        case (.tts, true): L("Vorlesen schickt Antworttexte unverschlüsselt an „%@“", c.host)
        }
    }
    /// Zeile im Reiter „Änderungen“: Host, http/https und ob ein API-Schlüssel mitgeht (`hasKey`: Schlüssel im Schlüsselbund).
    public static func voiceEndpointDetail(_ c: VoiceEndpointChange, hasKey: Bool) -> String {
        let transport = c.plainHTTP ? L("http, unverschlüsselt") : "https"
        let key = switch (hasKey, c.plainHTTP && !c.localNetwork) {
        case (false, _): L("ohne API-Schlüssel")
        case (true, false): L("mit API-Schlüssel %@", c.keyName)
        case (true, true): L("API-Schlüssel %@ geht über http nicht hinaus, Anfragen scheitern", c.keyName)
        }
        return c.kind == .stt
            ? L("Spracherkennung über „%@“ (%@, %@; Aufnahmen verlassen den Mac)", c.host, transport, key)
            : L("Vorlesen über „%@“ (%@, %@; Antworttexte verlassen den Mac)", c.host, transport, key)
    }
    /// Teil der Frage zu einer settings.json-Lockerung: ein von außen gesetztes Cloud-Modell.
    public static func cloudModelQuestion(_ m: ModelSelection) -> String {
        L("Cloud-Modell „%@“ von %@ eingeschaltet", m.id, m.provider.displayName)
    }
    /// Zeile im Reiter „Änderungen“: Anbieter, Modell und was den Mac verlässt.
    public static func cloudModelDetail(_ m: ModelSelection) -> String {
        L("Cloud-Modell %@ · %@ (Anweisungen, Gedächtnis, Kontextzeile, Screenshots und Werkzeug-Ergebnisse gehen an %@)",
          m.provider.displayName, m.id, m.provider.displayName)
    }
    public static func noticeFeedQuestion(_ f: NoticeFeedChange) -> String {
        f.plainHTTP ? L("Meldungen von ntfy „%@“ (Topic %@, unverschlüsselt) eingeschaltet", f.host, f.topic)
            : L("Meldungen von ntfy „%@“ (Topic %@) eingeschaltet", f.host, f.topic)
    }
    /// Zeile im Reiter „Änderungen“: Server, Topic und was hinausgeht.
    public static func noticeFeedDetail(_ f: NoticeFeedChange) -> String {
        L("ntfy-Meldungen von „%@“, Topic %@ (%@; der Token LOTSE_NTFY_TOKEN geht an diesen Server, Meldungen werden nur angezeigt)",
          f.host, f.topic, f.plainHTTP ? L("http, unverschlüsselt") : "https")
    }
    /// Ein Satz im Reiter Allgemein: was mit einem Cloud-Modell den Mac verlässt.
    public static var cloudLeavesMac: String {
        L("Mit einem Cloud-Modell gehen Anweisungen, Gedächtnis, Kontextzeile, Screenshots und Werkzeug-Ergebnisse an den Anbieter.")
    }
    public static var memoryTitle: String { L("Gedächtnis") }
    public static let memorySubtitle = "memory.md"
    public static var memoryMeanwhile: String { L("Bis du zustimmst, gilt der bisherige Stand; „Ablehnen“ verwirft die neuen Einträge.") }

    // MARK: Diff

    public static func diffNewFile(_ path: String, executable: Bool) -> String { executable ? L("Neu: %@ (ausführbar)", path) : L("Neu: %@", path) }
    public static func diffRemovedFile(_ path: String) -> String { L("Entfernt: %@", path) }
    public static func diffChangedFile(_ path: String) -> String { L("Geändert: %@", path) }
    public static func diffExecutable(_ on: Bool) -> String { on ? L("Jetzt ausführbar.") : L("Nicht mehr ausführbar.") }
    public static func diffBinary(_ bytes: Int) -> String { L("(Binärdatei, %lld Bytes)", bytes) }
    public static func diffBinaryChanged(_ old: Int, _ new: Int) -> String { L("(Binärdatei geändert, %lld → %lld Bytes)", old, new) }
    public static var diffEmpty: String { L("(leer)") }
    public static var diffInvisibleOnly: String { L("(Nur unsichtbare Zeichen oder Leerzeilen geändert.)") }

    // MARK: Probleme beim Lesen

    public static var problemMissing: String { L("Ordner fehlt") }
    public static var problemNotFolder: String { L("Kein Ordner") }
    public static var problemNotFile: String { L("Keine gewöhnliche Datei") }
    public static var problemUnreadable: String { L("Nicht lesbar") }
    public static func problemDanglingLink(_ path: String) -> String { L("Verknüpfung „%@“ zeigt ins Leere", path) }
    public static func problemLinkOutside(_ path: String) -> String { L("Verknüpfung „%@“ zeigt aus dem Ordner hinaus", path) }
    public static func problemTooManyFiles(_ n: Int) -> String { L("Mehr als %lld Dateien", n) }
    public static func problemTooLarge(_ bytes: Int) -> String { L("Zu groß (höchstens %lld MB)", bytes / 1024 / 1024) }
    /// `skills/` oder `tools/` ist selbst eine Verknüpfung: alles darin liegt außerhalb des Lotse-Ordners.
    public static func problemLinkedArea(_ area: String) -> String {
        L("%@/ im Lotse-Ordner ist eine Verknüpfung auf einen Ordner außerhalb; dort löscht und ändert Lotse nichts. Bitte am Ziel selbst aufräumen.", area)
    }
    public static var problemLinkedRestore: String { L("Der Ordner ist eine Verknüpfung; Lotse schreibt nicht in fremde Ordner. Bitte am Ziel zurücksetzen.") }
    public static var problemCopyMissing: String { L("Die bestätigte Kopie fehlt.") }

    // MARK: Umzug

    /// `moved`: die Dateien, die wirklich in `backup` liegen (nur sie werden genannt).
    public static func movedFile(_ home: String, backup: String?, moved: [String]) -> String {
        L("Lotse ist umgezogen. Einstellungen, MCP-Server, eigene Anweisungen und Gedächtnis liegen jetzt in %@.", home) + "\n"
            + (backup.flatMap { moved.isEmpty ? nil : L("Diese alten Dateien liegen unverändert in %1$@: %2$@.", $0,
                                                        moved.joined(separator: ", ")) + "\n" } ?? "")
            + L("Dieser Ordner wird nicht mehr gelesen und kann gelöscht werden.") + "\n"
    }
    public static func bothExistNotice(_ legacy: String, _ home: String) -> String {
        L("%1$@ und %2$@ enthalten beide Einstellungen. Lotse nutzt %2$@ und lässt %1$@ unverändert.", legacy, home)
    }
    public static func migrationFailedNotice(_ home: String, _ reason: String) -> String {
        L("Umzug nach %@ gescheitert (%@). Lotse startet dort mit Standardwerten; der alte Ordner bleibt unverändert.", home, reason)
    }
}
