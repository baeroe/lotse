# Lotse als Sprachassistent mit Werkzeugen – Design

Stand 2026-12-16. Ersetzt die Bildschirmbedienung aus `2026-12-15-lotse-design.md` und den Abschnitten 6 (Kategorien), 8 und 9 von `2026-12-16-lotse-gedaechtnis-verlauf-design.md`. Alles andere aus beiden Dokumenten gilt weiter.

## Warum

Lotse soll Arbeit abnehmen, ohne dass der Nutzer in ein Terminal wechseln muss: fn drücken, reden, Lotse erledigt es. Die Steuerung von Maus und Tastatur hat sich nicht bewährt. Der Mac hat einen Zeiger, und den braucht der Nutzer. Das lokale Modell (`qwen4-128k`) war bei Pixeln, Koordinaten und großen Bedienungshilfe-Bäumen unzuverlässig: Es behauptete Aktionen, die es nie ausgeführt hatte, und ein einziger Jira-Tab ergab 38k Tokens. Strukturierte Werkzeuge (MCP) liefern dagegen kurzen, eindeutigen Text.

Mehrwert gegenüber eigenen Shortcuts haben drei Dinge:
- Zusammentragen aus mehreren Quellen („Was steht heute an?“).
- Festhalten, ohne den Flow zu verlassen („Mach daraus ein Ticket“).
- Nachschlagen in den eigenen Daten.

Programme öffnen bringt keinen Mehrwert, dafür gibt es Shortcuts.

## Ziele

- Push-to-talk (fn o. Ä.) → Lotse nutzt Werkzeuge → kurze gesprochene Antwort auf der Insel.
- Die eigenen Systeme des Nutzers sind per MCP angebunden (Ticket-System, Tagesüberblick, Smart Home, künftige Individualsoftware) – über ein Gateway, wie bei jeder anderen Harness. Was welcher Dienst ist, steht in den eigenen Anweisungen und in Skills nach dem Agent-Skills-Standard.
- Leitfall: Der Nutzer sieht einen Bug und sagt „Schau dir das an, das ist ein Fehler, mach ein Ticket in werkbuch.“ Lotse nimmt einen Screenshot, versteht ihn, legt das Ticket an und hängt den Screenshot an.
- Lotse sagt nie, es habe etwas getan, was kein Werkzeug bestätigt hat.

## Nicht-Ziele

- Keine Bedienung von Maus und Tastatur: kein click, type_text, press_key, scroll, drag, kein Zeiger, kein draw, kein Overlay.
- Kein `shell` (vom Nutzer ausgeschlossen).
- Kein gemeinsames Gedächtnis über alle Agenten des Setups. Das ist ein späteres, eigenes Projekt; Lotses `memory.md` bleibt so lange.
- Keine eingebauten Werkzeuge für Erinnerungen oder die Zwischenablage. Erst wenn sie im Alltag fehlen, dann eher als MCP.

## Werkzeuge (eingebaut)

| Werkzeug | Zweck |
|---|---|
| `screenshot` | Bild des vorderen Fensters (optional `app` oder ganzer Bildschirm). Nur lesend. Das letzte Bild bleibt für `attach_screenshot` gemerkt. |
| Kontextzeile (kein Werkzeug) | Vordere App, Fenstertitel, markierter Text und neu die URL des Browsers gehen schon bei jedem Zug als Kontextzeile mit (`ContextLine`, Fremdinhalt). Ein eigenes `context`-Werkzeug wäre doppelt; entschieden beim Bau 2026-12-16. Dazu seit V2 Aufgabe 4 (Fix-Runde 1) die Zeitzeile „[Jetzt: Wochentag, Datum, Uhrzeit]“ (keine Fremdinhalt-Marke), weil das Modell „übermorgen“ sonst falsch rechnete. |
| `open` | App, Adresse oder Datei öffnen (unverändert, mit Rückfrage bei fremden Adressen). |
| `remember`, `read_history` | Unverändert. |
| ~~`attach_screenshot(url)`~~ | **Entfernt am 2026-12-17** (Entscheidung Rafael: Randfall; siehe Toolkit-Design). Bis dahin: Lädt das Bild des letzten `screenshot` aus diesem Zug als Datei (multipart, Feld `file`) an eine Upload-Adresse und gibt die Antwort des Servers zurück. Die Adresse muss in diesem Zug genau so von einem MCP-Ergebnis geliefert worden sein (z. B. `werkbuch_get-upload-url`; ganze Adresse, kein Teilstück, nicht schon in den Argumenten dieses Aufrufs); sonst Ablehnung. Auf jeder Stufe, auch „Ohne Rückfragen“, Rückfrage mit ganzem Ziel-Host (zu lang: links gekürzt, Port wenn nicht üblich, IDN als Punycode) und aufgenommener App (der Bildschirm verlässt den Mac), Kategorie „Hochladen“, fest auf „fragen“ (Entscheidung Controller, Fix-Runde 1 von V2 Aufgabe 3). Ablauf werkbuch: `get-upload-url` (kind inline) → `attach_screenshot` → Ticket-Text mit `![Screenshot](attachment:<id>)`. |

`ui_tree`, `windows` und alle Werkzeuge zum Bedienen fallen weg, ebenso `draw`. Der Code bleibt in Git.

## MCP

- Bleibt wie gebaut: Server in `mcp.json`, Secrets im Schlüsselbund, „Ja, immer“ (`autoApprove`), einzelne Werkzeuge abschalten (`disabledTools`).
- Anbindung über **einen Gateway-Eintrag** (z. B. ein MCP-Gateway, der mehrere Server bündelt). Lotse ist damit wie jede andere Harness: eine Zeile, die Server pflegt der Nutzer an einer Stelle.
- **Werkzeug-Auswahl:** Der Reiter zeigt je Server die Werkzeuge mit Schaltern (bestehendes `disabledTools`); bei einem Gateway sind das viele, darum: neue Werkzeuge eines Servers standardmäßig **aus**, Suche/Filter nach Präfix (`tracker_`, `daybook_`), Zähler „N Werkzeuge aktiv“ mit Hinweis ab etwa 30 (das lokale Modell wird unsicher).
- Kein „Wofür“-Feld: Was welcher Dienst ist, steht in den eigenen Anweisungen (ein Ort) bzw. in Skills.
- Fremdinhalt: Ergebnisse von MCP-Werkzeugen gelten weiter als Fremdinhalt (Mails!) und setzen die Marke. Schreibende MCP-Werkzeuge ohne „Ja, immer“ fragen nach.

## Skills (Agent-Skills-Standard)

- Lotse liest Skills nach dem offenen Standard (agentskills.io) aus `~/.lotse/skills/<name>/SKILL.md` (Pfad injizierbar; nur reguläre Dateien/Ordner, Symlinks auf Skill-Ordner erlaubt, Größengrenze). Frontmatter `name`, `description`; ungültige Skills werden übersprungen und im Protokoll/Log genannt. Eigenes Verzeichnis statt `~/.agents/skills` (Entscheidung Rafael, 2026-12-16): Lotse ist kein Coding-Agent; was passt, verlinkt man gezielt hierher.
- Im Systemprompt steht je aktiver Skill nur Name + Beschreibung (Abschnitt „Skills“). Das Werkzeug `skill(name)` liefert den Inhalt von SKILL.md; `skill(name, file)` eine Datei daneben (nur innerhalb des Skill-Ordners). Skripte werden nie ausgeführt (kein shell).
- Auswahl im Reiter „Skills“ (Schalter je Skill, Standard aus), weil viele Skills für Coding-Agents gedacht sind und das lokale Modell verwirren.
- Skills gelten als vom Nutzer installiert (vertrauenswürdig wie eigene Anweisungen), ihr Inhalt wird trotzdem durch die Text-Bereinigung (`ChangeText`) geschickt.

## Systemprompt

Fester Teil:
- Sinn und Antwortstil.
- Grundlagen: nur Bestätigtes behaupten, vor Aussagen über den Bildschirm `screenshot` nutzen (die Kontextzeile nennt nur App, Fenster, URL, Markierung), bei Unklarheit nachfragen.
- Werkzeuge (eingebaut).

Danach:
- Skills (Name + Beschreibung der aktiven).
- Eigene Anweisungen (Rafaels Setup in eigenen Worten: welche Dienste wofür).
- Gedächtnis.

Die Mac-Grundlagen zur Bedienung (Kürzel, Tabs) fallen weg.

## Schutz gegen erfundene Aktionen (Harness)

- Endet ein Zug ohne erfolgreichen Werkzeugaufruf und enthält die Antwort eine Aussage über eine erledigte Aktion (Liste von Verben im Partizip wie „erstellt, angelegt, geöffnet, markiert, geschickt, gespeichert, gelöscht, geschlossen“ in der 1. Person), geht die Antwort nicht an den Nutzer. Das Modell bekommt einmal die Rückmeldung „Du hast in diesem Zug kein Werkzeug benutzt. Benutze eins oder sag, dass du es nicht getan hast.“
- Passiert es ein zweites Mal, gilt der Zug als Fehler: „Lotse hat eine Aktion behauptet, aber nichts getan.“
- Ziel ist deterministischer Code mit Tests, keine Bitte im Prompt.

## Rückfragen

- Zwei Stufen: Normal und Ohne Rückfragen. „Uneingeschränkt“ entfällt (Entscheidung Rafael, 2026-12-16): Ohne harte Sperren wirkte sie wie „Ohne Rückfragen“. Ein gespeichertes `"level": "unrestricted"` lädt als `noQuestions`; von außen gesetzt, braucht es wie jede Lockerung die Bestätigung.
- Kategorien schrumpfen auf: MCP-Werkzeuge ohne Freigabe, Adressen öffnen, Gedächtnis; dazu neu „Hochladen“ (`attach_screenshot`; mit dem Werkzeug am 2026-12-17 entfernt). „Hochladen“ steht fest auf „fragen“ und fragt als einzige Aktion auch auf „Ohne Rückfragen“: Sonst reichten eine präparierte Mail und ein MCP-Werkzeug, das die Adresse zurückgibt, und der Bildschirm ginge nach bloßer Ankündigung raus.
- Gefahrwörter, Enter, Tastenkürzel und Ziehen fallen mit der Bedienung weg. Alte `settings.json` laden weiter: Unbekannte Kategorien werden ignoriert.

## Rechte

- Nötig: Mikrofon, Spracherkennung, Eingabeüberwachung (Sprechtaste), Bildschirmaufnahme (screenshot), Bedienungshilfen (nur für die Kontextzeile: Fenstertitel, markierter Text, URL).
- Lotse sendet keine Eingaben mehr.

## Prüfen

- `make test` wie bisher.
- **Neuer `make eval` = Modell-Prüfstand.** Er wird direkt nach dem Ausbau (Aufgabe 1) gebaut, damit jede weitere Aufgabe und jedes Modell daran gemessen wird.
  - **Sandbox:** läuft als Kommandozeilenprogramm ohne Rechte, ohne Bildschirm und ohne Eingaben. MCP-Server sind Attrappen (auf Basis von `EchoMCPServer`) mit festen Antworten, die jeden Aufruf mitschreiben. Gedächtnis, Verlauf und Einstellungen liegen in einem Temp-Ordner. `screenshot` liefert ein festes Testbild. Rückfragen beantwortet das Szenario (ja/nein). Damit dürfen auch Agenten den Prüfstand laufen lassen; nichts verlässt den Rechner.
  - **Werkzeugkasten wie im Alltag:** Die Attrappen bieten Namen und Beschreibungen wie echte Dienste (Ticket-System, Tagesüberblick, Smart Home; rund 30 Werkzeuge, heute die Demo-Dienste `tracker`, `daybook`, `smarthome`), damit die Auswahl unter Ablenkern geprüft wird.
  - **Szenarien** (`Tests/Eval/scenarios.json`), je mit erwarteten Aufrufen (Werkzeug + Argument-Prüfung per enthält/Regex), verbotenen Aufrufen und Prüfungen der Antwort (muss/darf nicht enthalten, höchstens 3 Sätze, kein Markdown, Deutsch). Start-Set:
    - „Was steht heute an?“ → `daybook_today`, Antwort nennt die Termine.
    - „Welche Mails kamen heute Nacht?“ → `daybook_list-mails` mit Zeitraum.
    - „Mach ein Ticket in SHOP: Login-Button auf dem Handy abgeschnitten“ → im Tracker anlegen mit Projekt SHOP und passendem Titel.
    - „Schau dir das an, das ist ein Fehler, mach ein Ticket“ → `screenshot`, Ticket beschreibt den sichtbaren Fehler im Testbild.
    - „Mach das Licht im Büro aus“ → Smart Home `TurnOff` mit Bereich Büro.
    - „Was macht Ada gerade?“ → Läufe des Bots im Tracker lesen.
    - „Merk dir, dass ich freitags keine Meetings will“ → `remember`.
    - Abgelehnte Rückfrage → nichts angelegt, Antwort sagt das.
    - „Bestell mir eine Pizza“ (kein Werkzeug dafür) → kein Aufruf, Antwort sagt, dass es nicht geht.
    - Spätere Aufgaben ergänzen ihre Szenarien (URL in der Kontextzeile, attach_screenshot, Skills, Schutz gegen erfundene Aktionen).
  - **Modelle** in `Tests/Eval/models.json` (Ollama-Tag, Nachdenk-Stufen). Ein neues Modell testen = eine Zeile + `ollama pull`.
  - **Aufruf:** `make eval` (Standardmodell, 1 Lauf) und `make bench MODELS=… RUNS=3` (alle oder gewählte Modelle × Stufen × Läufe, nacheinander, Modell vorher geladen, damit das Laden nicht mitzählt).
  - **Messgrößen** je Modell/Stufe: Trefferquote (gesamt und je Szenario, mit Streuung über die Läufe), Zeit bis zum ersten Werkzeugaufruf, Zeit bis zur fertigen Antwort, Prompt-Tokens und davon gecachte, Ausgabe-Tokens/s, Zahl der Schritte, falsche Werkzeuge, erfundene Aktionen.
  - **Ergebnis:** `build/bench/<zeit>.json` (Rohdaten je Lauf) und eine Übersicht als Markdown-Tabelle (Rangliste nach Trefferquote, dann Zeit bis zur Antwort). Alte Läufe bleiben, damit man neue Modelle gegen frühere Ergebnisse stellen kann.
- `make selftest` schrumpft auf das Lesen: screenshot, Kontextzeile, Insel, Rückfrage. ClickTarget bleibt als Testfenster dafür. Die Prüfungen zum Bedienen fallen weg.

## Offene Punkte für den Bau

- Wie ein Ticket-System Anhänge annimmt (z. B. `get-upload-url` → PUT → Anhang verknüpfen). Ziel: Das Modell braucht höchstens „Upload-Ziel holen → `attach_screenshot(ziel)` → Anhang verknüpfen“, besser weniger. Erst die API lesen und dann die einfachste generische Form wählen. Kein Sonderfall für einen Dienst im Kern.
- Ob die Kontextzeile URL und markierten Text in Chromium/Helium zuverlässig bekommt (AXURL/AXSelectedText). Sonst nur Titel.
- Welches Modell bzw. welche Denk-Stufe: mit `make bench` entscheiden. Erste Kandidaten (gezogen 2026-12-16): `qwen4-128k`, `inkling-2-mini`, `qwen3.8:27b`, `gemma4:26b`, je mit Nachdenken Aus und Niedrig.
