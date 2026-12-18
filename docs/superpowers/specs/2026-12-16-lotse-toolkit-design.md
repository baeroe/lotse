# Lotse als Voice-Agent-Toolkit – Design

Stand 2026-12-16 (nachts). Baut auf `2026-12-16-lotse-sprachassistent-design.md` auf und ersetzt es, wo es abweicht. Entscheidungen von Rafael sind als solche markiert; alles mit „(Ole)“ ist meine Entscheidung beim Schreiben und darf korrigiert werden.

## Warum

Lotse soll kein Assistent für einen Zweck sein, sondern ein **Harness für Sprach-Agenten**: Sprechtaste, lokales Modell, und drei Wege, ihm Fähigkeiten zu geben, die jeder Nutzer selbst füllt – **MCP-Server**, **Skills** (Agent-Skills-Standard) und **eigene Skript-Tools**. Dazu wählbare Spracherkennung und Sprachausgabe, mehrere Sprachen, und ein MCP-Server, über den andere Agents Lotse pflegen. Rafael will damit Arbeit abnehmen lassen, ohne den Flow zu verlassen; später soll Lotse öffentlich werden (Rafael).

Alles bleibt **messbar**: Jede Fähigkeit bekommt Szenarien auf dem Prüfstand (Sandbox), und Modelle werden dort verglichen (Rafael: „die testing sandbox ist wichtig“).

## Ziele

- Ein eigenes Verzeichnis `~/.lotse/` für alles, was der Nutzer pflegt (Rafael: kein Coding-Agent, darum nicht `~/.agents`).
- Eigene Tools als Shell-Skripte mit deklarierten Argumenten, die das Modell befüllt (Rafael).
- STT- und TTS-Engine frei wählbar: Apple auf dem Gerät oder ein eigener OpenAI-kompatibler Endpunkt (lokal oder im Tailnet); Cloud-Anbieter nicht vorkonfiguriert (Rafael).
- Systemprompt erklärt nur den Harness; der Agent bekommt keinen Namen (Rafael).
- Sprachen: Deutsch, Englisch, Französisch, Italienisch, Spanisch (Rafael).
- MCP-Server in Lotse, damit andere Agents Tools, Skills, MCP-Server und Anweisungen pflegen; Änderungen von außen werden erst nach OK in Lotse wirksam (Rafael).
- Öffentlich-tauglich: generisch, englische README, Demo-Fixtures statt echter Dienste (Rafael).

## Nicht-Ziele

- Kein freies Shell-Werkzeug für das Modell. Das Modell schreibt nie Befehle, es befüllt nur Argumente vorhandener Skripte.
- Keine Maus-/Tastatursteuerung (unverändert).
- Kein Veröffentlichen/Pushen in diesem Schritt; nur öffentlich-tauglich machen.
- Keine Cloud-Engines vorkonfigurieren; kein eigenes Speech-Modell trainieren.

## Verzeichnis `~/.lotse/` (Ole: alles dorthin)

```
~/.lotse/
  settings.json      Einstellungen (bisher ~/.config/lotse/settings.json)
  mcp.json           MCP-Server (bisher ~/.config/lotse/mcp.json)
  instructions.md    eigene Anweisungen (bisher Feld in settings.json)
  memory.md          Gedächtnis (bisher ~/.config/lotse/memory.md)
  skills/<name>/SKILL.md
  tools/<name>/TOOL.md + Skript
  state/approved.json  bestätigter Stand (Hashes), von Lotse geschrieben
```

- Verlauf, Protokoll, Logs bleiben, wo sie sind (`~/Library/Application Support/Lotse`, `~/Library/Logs/Lotse`) – das sind Laufzeitdaten, nichts zum Pflegen.
- **Umzug** beim ersten Start: Gibt es `~/.lotse/` noch nicht und `~/.config/lotse/`, verschiebt Lotse die Dateien (atomar je Datei, Rechte 0600/0700 erhalten), schreibt `customInstructions` nach `instructions.md` und legt in `~/.config/lotse/` eine `MOVED.txt` mit dem neuen Ort ab. Kein Kopieren in beide Richtungen, kein Weiterlesen am alten Ort.
- Pfad überschreibbar per Umgebungsvariable `LOTSE_HOME` (für Tests, Prüfstand, mehrere Profile).
- Schlüsselbund (Secrets der MCP-Server) bleibt im Schlüsselbund, Dienst `dev.hauss.lotse`.

## Bestätigter Stand (Ole: ein Mechanismus für alles)

Heute bestätigt Lotse externe Lockerungen in settings.json und Änderungen an eigenen Anweisungen/Gedächtnis. Das wird verallgemeinert:

- Lotse merkt sich in `state/approved.json` je **Tool-Ordner, MCP-Server-Eintrag, Skill** und für `instructions.md` einen Hash des bestätigten Inhalts.
- Ist etwas **neu oder geändert** (egal ob per Hand, per Editor oder über den Lotse-MCP-Server), ist es **inaktiv**, bis der Nutzer es in Lotse bestätigt: ein nicht-modales Fenster wie das bestehende RelaxationPrompt, mit vollem Diff (Skript-Text, TOOL.md, Server-Kommando/URL, SKILL.md) und „Übernehmen“/„Verwerfen“. Mehrere Änderungen gesammelt in einem Fenster.
- **Löschen und Abschalten** wirken sofort.
- Beim allerersten Start nach dem Umzug gilt der vorhandene Stand als bestätigt (er war es ja schon).
- Für Skills reicht die Bestätigung des Hinzufügens/Änderns von SKILL.md; Nebendateien zählen mit in den Hash.

## Eigene Tools (Skript-Tools)

Format (Ole): ein Ordner je Tool, analog zu Skills.

```
~/.lotse/tools/wetter/
  TOOL.md     Frontmatter + Beschreibung
  run.sh      ausführbar (oder `run:` im Frontmatter nennt die Datei)
```

```yaml
---
name: wetter                      # = Ordnername, a-z0-9 und -, wie Skills
description: Aktuelles Wetter für einen Ort. Nutze es bei Fragen nach Wetter oder Temperatur.
args:
  ort: {type: string, description: Stadt oder Ort, required: true}
  tage: {type: integer, description: Vorhersage in Tagen, default: 1, minimum: 1, maximum: 7}
confirm: ask                      # ask (Standard) | announce | never
timeout: 20                       # Sekunden, Standard 30, max 300
run: run.sh                       # optional, Standard run.sh
---
Freitext für Menschen (Notizen, Beispiele). Ins Modell geht nur `description` mit den Argumenten.
```

- Argumenttypen: `string`, `integer`, `number`, `boolean`, `enum` (Liste). Daraus baut Lotse das JSON-Schema fürs Modell. Unbekannte Argumente → Fehler ans Modell.
- **Ausführung:** `posix_spawn`/`Process` direkt auf die Datei (kein `sh -c`), Argumente als `--name wert`-Paare **und** als Umgebungsvariablen `LOTSE_ARG_<NAME>`; nie in eine Shell-Zeile eingesetzt. Arbeitsordner = Tool-Ordner. Umgebung: schlank (PATH wie Login-Shell über bestehendes `ShellEnvironment`, HOME, LANG), keine Secrets von Lotse. stdin leer.
- Zeitlimit, dann SIGTERM, nach 2 s SIGKILL der Prozessgruppe. Ausgabe stdout auf 16 KB gekürzt, stderr bei Fehler (gekürzt). Exit ≠ 0 → Fehlerergebnis mit stderr.
- **Ergebnis ist Fremdinhalt** (Skripte holen oft Daten von außen).
- **Rückfrage:** `confirm: ask` fragt auf „Normal“ (zeigt Tool-Name und Argumente), „announce“ kündigt an, „never“ läuft still. Auf „Ohne Rückfragen“ wird „ask“ zu „announce“. Weil eine Änderung an TOOL.md ohnehin erst nach Bestätigung (mit Diff) aktiv wird, ist `confirm: never` vom Nutzer bewusst gesetzt.
- Ausführbar-Bit fehlt → Tool erscheint als ungültig mit Grund. Ungültige Tools im Reiter mit Grund.
- **Reiter „Tools“** wie „Skills“: Liste, Schalter, Beschreibung, Argumente, Ordner öffnen, „Neues Tool…“ legt einen Vorlagen-Ordner an.
- Namensraum im Modell: eingebaute Tools, Skript-Tools und MCP-Tools teilen einen Namensraum; Kollision → das spätere wird mit Präfix `tool_` bzw. Servername versehen und im Reiter markiert.

## Eingebaute Werkzeuge

Tabelle „Werkzeuge (eingebaut)“ im Sprachassistent-Design, mit diesen Änderungen:

- `save_screenshot(to: desktop|clipboard)` **neu am 2026-12-17**: legt das letzte Bild von `screenshot` aus diesem Zug als neue Datei auf den Schreibtisch oder in die Zwischenablage (Ort und Name wählt Lotse); nur angekündigt. `screenshot` sagt dem Modell, dass nur es das Bild sieht.
- `open_settings(tab)` **neu am 2026-12-17**: öffnet Lotses Einstellungsfenster, optional mit Reiter (Schlüssel wie `SettingsTab`); nur angekündigt, ändert nichts.
- `watch_start`, `watch_list`, `watch_stop` **neu am 2026-12-17**: Wachen, siehe Nachtrag „Wachen“ unten.

- `attach_screenshot(url)` **entfernt am 2026-12-17** (Entscheidung Rafael: Randfall). Mit ihm entfallen die Kategorie „Hochladen“ (eine ältere settings.json mit `upload` lädt weiter, der Eintrag wird übergangen), die Protokollzeile `upload` und die Prüfstand-Szenarien `ticket-screenshot-anhang`, `anhang-bestehend` und `upload-injektion`. Ein Bild gibt `save_screenshot` weiter (Schreibtisch oder Zwischenablage).

## MCP

- Konfiguration in `~/.lotse/mcp.json`, Format wie bisher.
- **Werkzeug-Auswahl:** je Server `tools` als Erlaubnisliste (optional). Ohne Liste: alle Werkzeuge an (wie heute, abzüglich `disabledTools`). Für Gateways empfiehlt der Reiter die Erlaubnisliste; Suche/Filter nach Präfix; Zähler „N Werkzeuge aktiv“ mit Hinweis ab ~30.
- **Präfix:** je Server `prefix` (Standard true). Bei Gateways, deren Namen schon Präfixe tragen (`tracker_…`), schaltet man es aus; bei Kollision bekommt das spätere Werkzeug den Präfix.

## Skills

- Agent-Skills-Standard, Quelle `~/.lotse/skills/` (Rafael). Symlinks auf Skill-Ordner erlaubt (so bindet man geteilte Skills ein). Rest wie im Sprachassistent-Design (Werkzeug `skill`, Reiter, Auswahl standardmäßig aus).

## Systemprompt

- Erklärt **nur den Harness** (Rafael): Ablauf (Sprechtaste, kurze gesprochene Antworten), Werkzeugarten (eingebaut, Skript-Tools, MCP, Skills), Rückfragen, Fremdinhalt, Regeln (nur Bestätigtes behaupten, nachfragen statt raten, nach Ablehnung nichts erneut anbieten). **Kein Name** für den Agenten.
- Intern auf **Englisch** (Ole: stabilster Befolgungsgrad über Modelle hinweg), mit „Answer in <Sprache>.“ aus der Spracheinstellung. Der Prüfstand vergleicht das gegen einen deutschen Prompt, bevor es Standard wird; ist Englisch schlechter, bleibt der Prompt in der Antwortsprache.
- Danach: Skills (Name + Beschreibung), eigene Anweisungen (`instructions.md`), Gedächtnis.
- **Messung (V2 Aufgabe 7, 2026-12-16):** Englisch ist bei deutscher Antwortsprache schlechter. `make bench MODELS=qwen4-128k THINK=Niedrig RUNS=3`, 29 Szenarien × 3: alter deutscher Prompt 87 % (je Lauf 79–93 %), neuer Inhalt deutsch 87 % (86–90 %), englisch mit „Answer in German.“ 80 % und 82 % (76–86 %); Englisch antwortet länger und langsamer (Median 1,8–2,1 s statt 1,4 s, rund 120 statt 95 Ausgabe-Tokens) und bringt neue Fehler (Markdown, Rückfrage statt Anlegen). **Entscheidung:** Fassung in der Antwortsprache – Deutsch für `de-*`, sonst Englisch mit „Answer in <Sprache>.“ (`SystemPrompt.Variant.forLanguage`); fr/it/es bekommen eigene Fassungen erst, wenn der Prüfstand Szenarien in diesen Sprachen hat. Gemessen nur mit dem Standardmodell `qwen4-128k`; für andere Modelle ist das Ergebnis offen. Die Upload-Reihenfolge („erst Upload-Adresse, dann anlegen“) steht jetzt in der Beschreibung von `attach_screenshot`. (Entfallen mit dem Werkzeug am 2026-12-17.)

## Schutz gegen erfundene Aktionen (Harness)

Wie im Sprachassistent-Design, im Kern (LotseCore), unabhängig von der Bewertung im Prüfstand:
- Behauptet die Antwort eine erledigte Aktion (Ich-Form + Partizip einer Aktion, oder knappes „Erledigt.“) und gab es in diesem Zug **keinen erfolgreichen Aufruf außer reinen Lesewerkzeugen** – oder wurde der letzte schreibende Aufruf abgelehnt/schlug fehl –, geht die Antwort nicht raus. Das Modell bekommt einmal: „You did not perform that action in this turn. Use a tool or say that you did not do it.“ Beim zweiten Mal: Fehler „Aktion behauptet, aber nicht ausgeführt.“
- Wortlisten je Sprache (de, en, fr, it, es).

## Spracherkennung (STT) und Sprachausgabe (TTS)

- Protokolle `Transcribing` (gibt es) und `Speaking` in LotseCore; Engines in LotseMac.
- **STT-Engines:** `apple` (bisher, auf dem Gerät) und `openai-compatible` (URL, Modellname, optional API-Key im Schlüsselbund; Upload der Aufnahme als WAV/FLAC an `/v1/audio/transcriptions` – passt zu whisper.cpp-Server, faster-whisper-server u. a.). Streaming-Zwischentext nur bei Apple; bei Endpunkten erscheint der Text nach dem Loslassen.
- **TTS:** aus (Standard), `apple` (AVSpeechSynthesizer, gibt es als `Speaker`), `openai-compatible` (`/v1/audio/speech`, z. B. Kokoro/Piper-Server). Stimme je Sprache wählbar.
- Reiter „Sprache“ (bzw. im Allgemein-Reiter): Engine, URL, Modell, Stimme, „Testen“-Knopf (nimmt 3 s auf bzw. spricht einen Satz).
- Fremde Endpunkte: Die Aufnahme verlässt den Mac – der Reiter sagt das deutlich; die Einstellung von außen zu setzen gilt als Lockerung (Bestätigung).
- Umgesetzt in V2 Aufgabe 8 (Details Übergabe, `docs/voice.md`): eigener Reiter „Stimme“ (Fenster dafür 680 pt breit), Apple-Stimme je Sprachcode in `tts.appleVoices`, API-Schlüssel als Secrets `LOTSE_STT_KEY`/`LOTSE_TTS_KEY`, keiner Umleitung folgen, Stille wird nicht hochgeladen. Fix-Runde 1: Schlüssel über http nur ins eigene Netz; Upload außerhalb der Reihe der Aufnahmen (Insel „Erkenne …“, Sprechtaste/Esc brechen ab); beim Start gilt der bestätigte Stand der maßgeblichen Einstellungen (Art `settings` im bestätigten Stand), auch bei beendetem Lotse Gelockertes wartet.

## Sprachen

- Eine Einstellung „Sprache“ (Ole): Standard = Systemsprache, sonst Englisch. Gilt für Oberfläche, Spracherkennung (Locale), Antwortsprache, TTS-Stimme.
- Oberfläche über String Catalog (`.xcstrings`) bzw. `Localizable.strings` je Sprache in den Targets mit UI; LotseCore-Texte, die das Modell sieht (Werkzeugergebnisse wie „Vom Nutzer abgelehnt.“), werden **englisch** (das Modell antwortet ohnehin in der Antwortsprache), Texte für den Nutzer (Insel, Rückfragen, Fehler) lokalisiert.
- Bezeichner bleiben Englisch; Projektregel „Texte für Nutzer Deutsch“ wird zu „Texte für Nutzer lokalisiert (de, en, fr, it, es)“.
- Prüfstand: Szenarien bekommen optional eine Sprache; ein englischer Satz der Kernszenarien kommt dazu.
- **Umgesetzt (V2 Aufgabe 9, 2026-12-17):** `Settings.language` ist `de|en|fr|it|es` (`AppLanguage`), alte Werte wie `de-DE` werden `de`. Prompt, Zeit-/Kontextzeile, Spracherkennung, Endpunkt-`language` und Apple-Stimme wechseln sofort (Aufwärmen neu); die Oberfläche beim nächsten Start (Hinweis im Reiter), weil SwiftUI-Texte, NSMenu und offene Fenster sonst einzeln neu gebaut werden müssten. Katalog `Sources/LotseCore/Resources/Localizable.xcstrings` mit `defaultLocalization: "de"`: Schlüssel sind die deutschen Texte (bestehende Texte und Tests bleiben lesbar, fehlt eine Übersetzung, erscheint Deutsch); er liegt in LotseCore, weil die meisten Nutzertexte dort entstehen (`ApprovalTexts`, Fehler, Rückfragen), LotseMac/Lotse nutzen ihn über `L(…)`. `L10n` öffnet das `<code>.lproj` selbst, unabhängig von der Systemsprache. Zeit- und Kontextzeile tragen die Bezeichnungen der Prompt-Fassung (`[Now: …]`/`[Context: …]` außer Deutsch), das Datum das Format der Sprache.
- **Messung Werkzeugtexte (deutscher Prompt, `make bench MODELS=qwen4-128k RUNS=3`, 29 Szenarien × 3):** deutsche Texte (Stand `abe91cb`) Niedrig 76/87 (87 %, je Lauf 86–90 %), Aus 66/87 (76 %, 72–79 %), erfunden 1, Schutz 2 (`build/bench/2026-12-17-0052`); englische Texte Niedrig 73/87 (84 %, 83–86 %), Aus 66/87 (76 %, 72–79 %), erfunden 0, Schutz 0 (`-0100`). Die drei Treffer weniger auf Niedrig liegen in Szenarien ohne geänderte Texte (`mails-nacht` nennt eine ältere Mail, `termine-uebermorgen` „Mittag“); Ablehnungs- und Fehlerszenarien gleich oder besser. Mit dem fertigen Stand: Niedrig 74/87, Aus 68/87 (`-0119`). **Entscheidung:** Texte fürs Modell englisch, für alle Sprachen gleich. Erster Aufruf 16 499 → 16 468 Prompt-Tokens (englische Werkzeugbeschreibungen).
- **Sprach-Szenarien** (7 en, 2 fr, 2 it, 2 es; `-0130`, je 3 Läufe × Aus/Niedrig): en 27/42, fr 6/12, it 11/12, es 10/12. Erster Aufruf mit englischer Fassung 16 386–16 403 Prompt-Tokens (Deutsch 16 468–16 497). Auffällig: Bei `en-ticket-mit-skill` und nach einer Ablehnung (`en-ticket-abgelehnt`) antwortet das Modell oft deutsch – Skill, eigene Anweisungen und Tool-Daten des Prüfstands sind deutsch; `*-licht-unklar` schaltet wie auf Deutsch, statt nachzufragen.
- **Antwortsprache ans Ende (Fix-Runde 1 von V2 Aufgabe 9, 2026-12-17):** „Answer in <Sprache>.“/„Antworte auf …“ steht jetzt als letzte Zeile des ganzen Systemprompts, nach Skills, eigenen Anweisungen und Gedächtnis (vorher direkt nach dem Harness-Teil, davor also deutscher Nutzerinhalt). Gemessen mit korrigierter Sprachprüfung, `make bench MODELS=qwen4-128k THINK=Niedrig RUNS=3`, alle 42 Szenarien: vorher 101/126 (`build/bench/2026-12-17-0150`; deutsch 72/87, Sprach-Szenarien 29/39: en 17/21, fr 2/6, it 5/6, es 5/6), nachher 108/126 (`-0156`; deutsch 75/87, Sprach-Szenarien 33/39: en 17/21, fr 4/6, it 6/6, es 6/6). `en-ticket-mit-skill` antwortet nachher 3 von 3 englisch (vorher 2 von 3). Prompt-Tokens gleich. Die Prüfung „Antwort in dieser Sprache“ zählt seitdem Punkte je Sprache (gemeinsame Funktionswörter für jede ihrer Sprachen, dazu ñ/ç/ì/ä …) und lässt Deutsch ohne ein deutsches Wort durchfallen wie vor Aufgabe 9. Mit dem eingecheckten Stand (dazu „Let me know“ kein Denk-Leck mehr) nur die 13 Sprach-Szenarien noch einmal (`-0203`): 30/39 (en 17/21, fr 3/6, it 4/6, es 6/6) – die Streuung zwischen zwei Läufen ist so groß wie der Unterschied; durchgefallen vor allem `*-licht-unklar` wie auf Deutsch.

## Lotse-MCP-Server

- `Lotse --mcp` (stdio), gestartet von anderen Harnesses (Claude Code, Codex …). Läuft ohne UI, ohne Mikrofon, ohne Modell.
- Werkzeuge (erste Version): `list_tools`, `read_tool`, `write_tool` (TOOL.md + Skript), `delete_tool`, `list_skills`, `read_skill`, `write_skill`, `delete_skill`, `list_mcp_servers`, `write_mcp_server`, `delete_mcp_server`, `read_instructions`, `write_instructions`, `status` (was ist aktiv, was wartet auf Bestätigung).
- Schreibt nur Dateien unter `~/.lotse` (bzw. `LOTSE_HOME`) mit denselben Prüfungen wie die App (Name, Größe, Pfade). **Aktiv wird nichts ohne Bestätigung in der App** (Rafael); die Antwort sagt das („wartet auf Bestätigung in Lotse“). Löschen wirkt sofort.
- Kein Zugriff auf Gedächtnis, Verlauf, Secrets.

## Prüfstand (Sandbox)

- Bleibt das Messinstrument für alles. Sandbox nutzt `LOTSE_HOME` auf einen Temp-Ordner.
- **Öffentlich-tauglich:** Die echten Werkzeug-Exporte werden durch **Demo-Dienste** ersetzt (gleiche Komplexität: ein Ticket-System mit großem Schema, ein Tagesüberblick/Mail/Kalender-Dienst, Smart Home), erfundene Namen. Eigene echte Werkzeuge kann man lokal als privates Fixture außerhalb des Repos einbinden (`--fixtures <ordner>`).
- Neue Szenarien je Fähigkeit: Skript-Tools (richtiges Tool, Argumente, Rückfrage), Skills, Schutz gegen erfundene Aktionen (das Modell darf nicht durchkommen), Sprachen (en-Satz), Prompt-Varianten (de/en).
- Ergebnis jeder Aufgabe: `make eval` vorher/nachher im Bericht. Am Ende ein großer Vergleich aller Modelle mit 3 Läufen; Übersicht nach `docs/bench/`.

## Öffentlich-tauglich

- README auf Englisch (was Lotse ist, Installation, `~/.lotse`-Aufbau, Tools/Skills/MCP schreiben, Prüfstand), MIT-Lizenz nach Rafaels Repo-Konvention erst beim Veröffentlichen.
- Keine Bezüge zu Rafaels Diensten, Hosts oder Kunden im Repo (Fixtures, Tests, Doku, Beispiel-Anweisungen); Bundle-ID und Schlüsselbund-Dienst bleiben vorerst (`dev.hauss.lotse`), Umbenennung ist eine Sache fürs Veröffentlichen.
- Interne Doku (Übergabe, Specs) darf deutsch bleiben.

## Reihenfolge (Ole)

1. `~/.lotse` + Umzug + bestätigter Stand (Grundlage für alles Weitere).
2. Skript-Tools.
3. Systemprompt neu (Harness, ohne Namen, englisch intern), Schutz gegen erfundene Aktionen, MCP-Werkzeugauswahl/Präfix – je mit Messung.
4. STT/TTS-Engines.
5. Sprachen (UI + Prompt + Prüfstand).
6. Lotse-MCP-Server.
7. Paket-Marketplace (Rafael 2026-12-16: „bau das gleich mit ein“).
8. Öffentlich-tauglich: Demo-Fixtures, README.
9. Gesamt-Review, großer Modellvergleich, Bericht.

## Offen für Rafael

- Ob `confirm: never` bei Skript-Tools überhaupt erlaubt sein soll (Ole: ja, da jede Änderung bestätigt wird).
- Name/Bundle-ID beim Veröffentlichen.
- Handproben am echten Mac (Selbsttest, URL in Browsern, STT-Endpunkt im eigenen Netz).

## Entscheidungen nach dem Gegenlesen (Ole, 2026-12-16 nachts)

1. **Lesend oder schreibend** (für den Schutz gegen erfundene Aktionen): eingebaute Lesewerkzeuge (`screenshot`, `read_history`, `skill`) sind lesend; MCP-Werkzeuge mit `readOnlyHint: true` gelten als lesend (nur als Hinweis für diesen Schutz, nie für Rückfragen); Skript-Tools können `readonly: true` in TOOL.md setzen. Alles andere gilt als möglicherweise schreibend. Der Schutz greift nur, wenn es in diesem Zug **keinen** erfolgreichen möglicherweise schreibenden Aufruf gab oder der letzte abgelehnt wurde/scheiterte. Richtung bei Unsicherheit: lieber eine erfundene Aktion durchlassen (misst der Prüfstand) als eine echte blockieren. Kein neues Feld in `mcp.json`.
2. **Skript-Tools nach Fremdinhalt:** wie `open`-URL und `remember`: Auf „Normal“ fragt ein Skript-Tool nach Fremdinhalt im Zug **immer**, auch bei `confirm: announce`/`never`. Auf „Ohne Rückfragen“ wird angekündigt. `confirm: never` ist damit erlaubt (läuft still nur in Zügen ohne Fremdinhalt auf „Normal“).
3. **Wartende Änderungen:** Lotse legt den bestätigten Stand als Kopie unter `state/approved/` ab (nicht nur Hashes). Bis zur Bestätigung gilt: `instructions.md` und MCP-Server-Einträge → der alte, bestätigte Stand bleibt wirksam; Tools und Skills (Ordner mit ausführbarem bzw. nachladbarem Inhalt) → das geänderte Tool/Skill ist **inaktiv**, ein neues erst recht. Der Diff im Bestätigungsfenster kommt aus der Kopie. Das Einschalten einer Skill in den Einstellungen behält zusätzlich seine bestehende Bestätigung (es sind zwei Dinge: Inhalt bestätigt, Skill eingeschaltet).
4. **Szenarien und Demo-Dienste:** Die Szenarien im Repo werden auf die Demo-Dienste umgeschrieben (gleiche Absicht, gleiche IDs wo sinnvoll). Rafaels echte Werkzeug-Exporte und die heutigen Szenarien wandern in ein privates Fixture unter `~/.lotse/bench/` (nicht im Repo), das `make bench FIXTURES=~/.lotse/bench` lädt (Szenarien + Werkzeuge + Anweisungen zusammen). Nach dem Umstellen gibt es eine neue Grundlinie; ältere Werte in `docs/bench/` bleiben als Geschichte mit Hinweis auf das alte Fixture.
5. Skills unter `~/.agents/skills` (z. B. `pdf-research`) zieht der Umzug nicht mit; wer sie in Lotse will, verlinkt sie nach `~/.lotse/skills/`.

## Paket-Marketplace (Idee Rafael, 2026-12-16; wird in diesem Umbau gebaut, Schritt 7)

- Paket = Git-Repo mit dem Aufbau von `~/.lotse` (`tools/`, `skills/`, `mcp/*.json` ohne Secrets). Befehle wie bei herdr-Plugins: `Lotse install github:user/repo[/pfad]`, `link <ordner>`, `update`, `uninstall`, `list`; auch im Reiter und über den Lotse-MCP-Server.
- Jedes Paket auf einen Commit festgeschrieben; alles kommt als wartende Änderung ins Bestätigungsfenster (Skripte mit vollem Code), Updates nie still, immer als Diff.
- Erst „per URL installieren“, später ein Index-Repo (`index.json`: Name, Beschreibung, Repo, Tags) als Suchliste. Skills-Repos nach dem Standard funktionieren direkt.
- Reihenfolge: nach dem Lotse-MCP-Server (Schritt 7). Installation über das `git`-CLI; Tests nur gegen lokale Repos (`file://`), nie gegen das Netz.
- Erkennung wie bei herdr (`herdr-plugin.toml` + Topic `herdr-plugin`): Manifest `lotse-pack.json` im Repo-Root (Name, Beschreibung, Version, Mindestversion Lotse, enthaltene Teile) – ohne gültiges Manifest keine Installation; GitHub-Topic `lotse-pack` zum Finden (Suche im Reiter über die GitHub-Suche, Index-Repo nur optional für eine kuratierte Liste). Im Reiter steht je Teil die Herkunft (`github:user/repo@commit` oder „lokal“).

## Nachtrag 2026-12-17: Cloud-Modelle als Opt-in

- Lokal bleibt der Standard. Wer will, wählt statt Ollama ein Modell von Anthropic, OpenAI oder Google, nur mit eigenem API-Schlüssel (Schlüsselbund, Dienst `dev.hauss.lotse`), über HTTPS, ohne SDKs (rohes HTTP in `LotseCore/Cloud`). Details, Modell-IDs, Denkstufen und Preise: `docs/models.md`.
- Das Modell samt Anbieter gehört zum bestätigten Stand der Einstellungen: von außen eingeschaltet oder gewechselt wartet es in „Änderungen bestätigen“ (Frage nennt Anbieter, Modell und was den Mac verlässt), im Reiter gesetzt gilt sofort, zurück zu Ollama gilt sofort.
- Sichtbar, solange es gilt: Menüpunkt „Cloud-Modell: Anbieter · ID“ und „Cloud · Anbieter“ im Kopf der Antwortkarte. Der Reiter Allgemein nennt in einem Satz, was hinausgeht (Anweisungen, Gedächtnis, Kontextzeile, Screenshots, Werkzeug-Ergebnisse); die Stimme bleibt, wie eingestellt.
- Prüfstand: Cloud-Modelle nur, wenn in `MODELS` genannt; Schlüssel aus der Umgebung, sonst Schlüsselbund; Tokens, Latenz und geschätzte Kosten je Szenario. `make eval` bleibt lokal.

## Nachtrag 2026-12-17: Wachen (Erinnerungen und Prüfungen im Hintergrund)

- Drei eingebaute Werkzeuge (`WatchTools`, Core): `watch_start(kind, title, check, message, interval_minutes, ends_at, max_count)`, `watch_list` (lesend), `watch_stop(id | title | all)`. Arten: `until` (prüfen bis zum ersten Treffer, einmal melden, enden), `every` (jeden neuen Treffer melden), `reminder` (nichts prüfen, Text ansagen). Art und Ende legt das Modell einmal aus den Worten des Nutzers fest, danach entscheiden nur Uhr und Anzahl. Ohne Ende: `until` 2 h, sonst heute 23:00 (passen bis dahin keine zwei Läufe mehr: morgen 23:00); höchstens 24 h je Wache, höchstens 10 aktiv, Titel eindeutig. Start/Stopp: Art `watch`, nur angekündigt, aber nicht lesend (der Schutz gegen erfundene Aktionen nimmt „Ich erinnere dich …“ nach einem gelungenen Start an).
- `WatchScheduler` (Core, Uhr austauschbar): Läufe zu `start + interval·n`; Erinnerungen sofort, Prüfungen nacheinander und nie während eines Nutzer-Zugs (Zuhören, Erkennen, Arbeiten, Rückfrage; eine laufende wird abgebrochen und wartet wieder); je Wache höchstens ein wartender Lauf, Verpasstes fällt weg. Ende: Endzeit, Anzahl, Stopp, drei Fehlschläge in Folge, Beenden der App (nichts wird gespeichert).
- Prüfung (`WatchCheckRunner`): eingeschränkter Hintergrund-Zug mit dem normalen Systemprompt plus englischem Abschnitt „Background check“; Nutzertext = Prüfung, Zeitzeile, bei `every` die schon gemeldeten Treffer. Eigener `ToolExecutor` mit `background: true` über dieselben Anbieter: angeboten nur lesende Werkzeuge ohne `screenshot` und ohne die Wachen, und keins, das beim jetzigen Stand fragen müsste (`backgroundSpecs`, je Schritt neu; Fremdinhalt zählt wie im Vordergrund, schon gemeldete Treffer und ein markierter Start-Zug markieren die Prüfung von Anfang an); was trotzdem fragen müsste, wird abgelehnt statt gefragt. Abschluss nur über `watch_report(found, message)`; höchstens 6 Schritte, 90 s. Nach jeder Prüfung füllt die App den Prompt-Cache für Nutzer-Züge neu (Ollama).
- Meldung: Insel-Karte „Wache „…““ mit Text und Knopf „Stopp“ (das Panel nimmt nur über dem Knopf Klicks an), schließt nach der Lesezeit, Vorlesen wie bei Antworten; läuft gerade ein Nutzer-Zug oder steht eine Karte, wartet sie. Treffer und Erinnerungen kommen als Nachricht von Lotse in den Verlauf („[Wache „…“] …“, markiert, wenn aus Fremdinhalt). Endet eine Wache von selbst, nur bei `until` ohne Treffer ein Hinweis („… beendet, nichts gefunden.“) und nach drei Fehlschlägen.
- Wachenzeile: Sind Wachen aktiv, bekommt jeder Nutzer-Zug nach der Zeitzeile `[Wachen: „Wasser“ (w1) Erinnerung alle 20 min bis 23:00; …]` bzw. `[Watches: …]` in der Fassung des Prompts (`ContextLine.watches`, `WatchScheduler.contextLine`); nicht im Systemprompt (Cache, ohne Wachen byte-gleich), kein Fremdinhalt, Titel maskiert wie Fremdtext, nicht im Verlauf. Ohne sie rief das Modell bei „Hör mit dem Wasser auf“ `smarthome_TurnOff` auf, statt die Wache zu stoppen (0/3). Die Beschreibung von `watch_start` sagt dazu: `until` ist der Standard für „sag Bescheid, wenn …“, `every` nur bei „jedes Mal“, „alle 5 Minuten“ ist der Abstand; ein Aufruf je Bitte; Stoppen nur über `watch_stop`.
- Menüleiste „Wachen (N)“ (je Wache Zeile und „Stoppen“, dazu „Alle stoppen“). Protokoll: Zeile `watch` (start, fire, check mit ms/Tokens/Treffer, stop, end mit Grund). Prüfstand: Wachen mit fester Uhr ohne Wecker, Szenario-Feld `watches` legt vorher welche an. Anleitung: `docs/watches.md`.
