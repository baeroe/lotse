# Lotse: Leitstelle für Claude Code – Design-Nachtrag

Stand 2026-12-18. Löst den Sitzungs-Nachtrag (`2026-12-18-lotse-sitzungen-design.md`) in den Teilen herdr, Pills und Prozess-Scan ab; Meldungen (`2026-12-18-lotse-meldungen-design.md`) gelten weiter. Der Plan (Schritte 0–9) ist von Rafael abgenommen; alles mit „(Ole)“ ist eine Detail-Entscheidung beim Umsetzen und darf korrigiert werden.

## Warum

Rafael nutzt nur Claude Code, meist mehrere Sitzungen in Ghostty. Lotse soll sagen, welche davon ihn gerade braucht (Freigabe, Frage, fertig, Fehler), ihn auf Zuruf genau dorthin bringen und einfache Antworten weitergeben. Lotse beobachtet nur Sitzungen, die Rafael selbst startet; es startet keine und tippt nie ins Terminal.

## Nicht-Ziele

- Keine Tastatur- oder Mauseingaben, auch nicht ins Terminal (kein `tmux send-keys`, kein Ghostty `input text`/`send key`, kein `do script`).
- Lotse entscheidet nie selbst über eine Freigabe oder Frage: kein Prüfer, kein Modus (auch nicht Bypass), kein Modell. Jede Antwort kommt vom Nutzer (Taste, Klick, Stimme mit Rückfrage). Ohne Antwort gibt der Hook `{}` zurück, nie `deny`.
- Keine anderen Agenten (Codex, pi, OpenCode) und keine Hintergrund-Sitzungen von Claude (`claude --bg`); später.
- herdr ist ganz raus (Quelle, Einstellungen, Doku).

## 0. Probelauf (Ergebnisse)

Aufbau: Claude Code 2.1.352, tmux 3.8a, eigenes tmux (`-L lotseprobe`) mit sauberer Umgebung, Testprojekt im Temp-Ordner mit Projekt-Hooks in `<temp>/.claude/settings.json` (ein Python-Skript schrieb Ereignis, Eingabe, Umgebung und tty mit und wartete bei Bedarf auf eine Antwortdatei). `~/.claude/settings.json` blieb unberührt. Bildschirm per `tmux capture-pane`, Dialoge im Terminal per `tmux send-keys` beantwortet (nur Prüfwerkzeug). Gestartet ohne `--dangerously-skip-permissions` (`--permission-mode default`), einmal mit, einmal `claude -p`.

| Prüfung | Ergebnis |
|---|---|
| `claude agents --json` bei offener Freigabe | `status: "waiting"`, `waitingFor: "permission prompt"` |
| … bei offener Frage (`AskUserQuestion`) | `status: "waiting"`, `waitingFor: "input needed"` |
| … während ein `PreToolUse`-Hook die Frage hält | `status: "busy"`, kein `waitingFor` (der Dialog ist noch nicht da) |
| … ohne Dialog | `busy` bzw. `idle`; Felder je Eintrag: `cwd`, `kind`, `name`, `pid`, `sessionId`, `startedAt` (ms), `status`, `waitingFor` |
| Hauptsitzung: Dialog sichtbar, während `PermissionRequest` hält (60 s)? | **Ja**, ab der ersten Sekunde, parallel |
| Hook antwortet zuerst (`allow`) | Dialog schließt, Werkzeug läuft (`PostToolUse`), Zug endet (`Stop`) |
| Terminal antwortet zuerst | Werkzeug läuft; der Hook-Prozess läuft **weiter** bis zu seinem eigenen Ende; eine spätere Hook-Antwort (`deny`) bleibt **ohne Wirkung** |
| Terminal lehnt ab (Esc) | `Interrupt` mit `reason: "permission_denied"`, kein `PostToolUse`, kein `Stop` |
| Subagent (Hook-Eingabe mit `agent_id`) | Dialog erscheint **erst, wenn der Hook endet**; solange `busy` (Issue #82150 gilt weiter) |
| `PreToolUse` + `updatedInput.answers` für `AskUserQuestion` | wirkt (Antwort „Dog“ kam an), aber solange der Hook hält, sieht das Terminal **keine** Frage |
| `PermissionRequest` für `AskUserQuestion` | feuert direkt nach `PreToolUse`, **parallel** zum sichtbaren Dialog, auch mit `--dangerously-skip-permissions`; `allow` + `updatedInput` (`questions` + `answers: {"<Frage>": "<Label>"}`) beantwortet sie („Pear“, „Friday“) |
| `Notification` `permission_prompt` | rund 6 s nach `PermissionRequest`, auch bei Fragen; wird nicht gebraucht |
| tty im Hook | keins: stdin ist eine Pipe, `/dev/tty` gibt `ENXIO`; `$PPID` ist der claude-Prozess, dessen tty ist das Pane (`ttys035`) |
| Umgebung im Hook (tmux) | erbt claude: `TMUX=<socket>,<server-pid>,<n>`, `TMUX_PANE=%0`, `TERM_PROGRAM=tmux`, `CLAUDE_PID`, `CLAUDE_PROJECT_DIR`, `CLAUDE_CODE_SESSION_ID`, `CLAUDE_CODE_ENTRYPOINT=cli`, `CLAUDE_CODE_SESSION_ATTENDED=1` |
| `claude -p` | `PermissionRequest` feuert auch dort; `CLAUDE_CODE_ENTRYPOINT=sdk-cli`, `CLAUDE_CODE_SESSION_ATTENDED=0`, kein tty |
| Ghostty (nur lesend) | 1.4.0; sdef: `terminal` mit `tty`, `pid` (Vordergrund), `working directory`, Befehl `focus` (Fenster, Tab, Split). `get {tty, pid} of every terminal` lief ohne Rückfrage in 0,09 s und lieferte `/dev/ttys000` mit dem `login` des herdr-Clients; claude im herdr-Pane hatte `ttys032` (herdr-pty). Ohne herdr ist das claude-tty das Ghostty-tty |

Nicht geprüft: Auto-Modus (`--permission-mode auto`), `StopFailure` (braucht einen API-Fehler), Ghostty `focus` (hätte Fenster bewegt), Hook-Umgebung direkt in Ghostty ohne herdr (Ghostty setzt laut Doku `TERM_PROGRAM=ghostty`, `__CFBundleIdentifier=com.mitchellh.ghostty`).

### Was daraus folgt

- **Ein Antwortweg für Freigaben und Fragen:** blockierender `PermissionRequest`-Hook. Kein `PreToolUse`-Hook für `AskUserQuestion` (er versteckte die Frage im Terminal, solange er hält).
- **Haltezeit (Ole):** Hauptsitzung **10 Minuten** (`ClaudeHook.holdSeconds = 600`, Hook-`timeout` 660): das Terminal bleibt die ganze Zeit benutzbar, das Halten kostet nur einen wartenden Prozess. Lotse gibt den Hook früher mit `{}` frei, sobald die Sitzung weiterläuft (siehe 6). Subagent (`agent_id`) und kopflos (`CLAUDE_CODE_ENTRYPOINT` ≠ `cli` oder `CLAUDE_CODE_SESSION_ATTENDED=0`): **keine Haltezeit**, sofort `{}`, nur melden.
- **Zustand:** `claude agents --json` ist verlässlich für „wartet“ und unterscheidet Freigabe (`permission prompt`) und Frage (`input needed`); was genau ansteht, liefert der Hook.
- **Ort:** das tty des claude-Prozesses (libproc) und, aus dem Hook, `TMUX`/`TMUX_PANE`/`TERM_PROGRAM`. Bei Sitzungen ohne Hook liest Lotse dieselben Variablen aus der Umgebung des claude-Prozesses (`KERN_PROCARGS2`, eigener Nutzer).

## 1. Abbau

- herdr fällt ganz weg (`HerdrFeed`, `HerdrSocket`, Einstellung `notices.herdr.enabled`, Doku, Tests).
- Pills fallen weg (`PillsView`, `SessionPills`, `sessions.pills`, Antippen); an ihre Stelle tritt die Liste (5).
- Prozess-Scan nur noch für Eltern-Kette, tty und Umgebung eines bekannten claude-Prozesses (Sprung); kein 30-s-Lauf mehr.
- Codex und pi fallen mit weg (Ole, „nur Claude Code“): `HookAgent` kennt nur `claude`. `Lotse session …` bleibt als stiller Befehl (Exit 0, Hinweis auf stderr), damit alte Hooks nie eine zweite Lotse starten.
- Die Schalter „Wartet auf dich“/„Ist fertig“ heißen in settings.json `notices.agents.waiting`/`done`; ein alter Eintrag `notices.herdr.blocked`/`done` wird gelesen.

## 2. Quelle Claude Code

- **Liste:** `ClaudeAgentsFeed` ruft `claude agents --json` (Pfad: `claude` aus dem PATH der Login-Shell, sonst `~/.local/bin/claude`; 5 s Zeitlimit, stdout höchstens 1 MB) beim Start, bei jeder Änderung in `~/.claude/sessions/` (Dispatch-Quelle auf dem Ordner, 300 ms entprellt) und alle 10 s. `ClaudeAgents.parse` liest streng: Array von Objekten, nur `kind: "interactive"`, `sessionId` als Kennung (`SessionReport.validID`), `pid`, `status` (`busy|waiting|idle`, sonst unbekannt), `waitingFor`, `name`, `cwd`, `startedAt`; Fremdes (Name, Ordner) bereinigt wie bisher.
- **Hooks** (`Lotse hooks install claude`, Sicherung wie bisher, Marke `lotse-session-hook`): ein Befehl für alle Ereignisse, `Lotse hook claude --event <Name>`, liest das Hook-JSON von stdin (höchstens 256 KB) und schickt eine Zeile `{"claude": {…}}` an `notify.sock`.
  - Ereignisse: `SessionStart`, `UserPromptSubmit`, `PermissionRequest` (blockierend, Zeitlimit 660 s), `PostToolUse`, `PostToolUseFailure`, `Stop`, `StopFailure`, `Interrupt`, `SessionEnd`. Alle anderen mit Zeitlimit 10 s.
  - Felder (`ClaudeHookEvent`, alles gekürzt und bereinigt): `event`, `session_id`, `cwd`, `transcript_path`, `agent_id`, `tool_name`, eine Vorschau des Befehls bzw. der Datei (`tool_input.command`, `file_path`, `url`, höchstens 300 Zeichen), Fragen (`tool_input.questions`: höchstens 4 Fragen mit je höchstens 4 Optionen; das ganze `tool_input` geht zusätzlich roh mit, damit die Antwort es zurückgeben kann, höchstens 64 KB), `last_assistant_message` (höchstens 2000 Zeichen), `error`, `reason`, `source`.
  - Ort aus dem Hook: `pid` = `$PPID` (claude), dessen tty (libproc), `TMUX`, `TMUX_PANE`, `TERM_PROGRAM`, `__CFBundleIdentifier`, `ITERM_SESSION_ID`, `TERM_SESSION_ID`, dazu `CLAUDE_CODE_ENTRYPOINT`/`CLAUDE_CODE_SESSION_ATTENDED` für die Haltezeit.
- **Zusammenführen** über `sessionId` im `SessionBook`: Liste und Hooks schreiben in denselben Eintrag. Fehlen die Hooks, gibt es die Sitzung trotzdem (Zustand aus der Liste, Art aus `waitingFor`), nur ohne Befehl/Frage und ohne Antwortweg. Eine Sitzung verschwindet mit `SessionEnd` oder wenn sie in der Liste fehlt und ihr Prozess nicht mehr lebt.

## 3. „Das musst du tun“ (`AttentionItem`, Core)

- Felder: `id`, `session` (Kennung), `kind` (`permission`, `question`, `done`, `error`, `notice`), `title` (von Lotse formuliert, z. B. „Claude in lotse will `rm -rf build` ausführen“; Fremdes nur bereinigt und gekürzt in Backticks bzw. Anführungszeichen), `detail` (Frage bzw. letzte Antwort, gekürzt), `since`, `answers` (Freigabe: erlauben/ablehnen; Frage: Optionen 1–4), `request` (Kennung der wartenden Hook-Anfrage; ohne sie kann Lotse nur hinführen).
- Reihenfolge: Freigaben und Fragen, dann Fehler, dann fertig, dann Meldungen; je Gruppe älteste zuerst (wer am längsten wartet, oben).
- Verschwindet von selbst: Freigabe/Frage, sobald die Sitzung weiterläuft (Hook `PostToolUse`, `PostToolUseFailure`, `Interrupt`, `Stop`, `UserPromptSubmit`, `SessionEnd` oder Liste ≠ `waiting`); fertig/Fehler mit dem nächsten Prompt. „Fertig“ und „Fehler“ gelten nach dem Sprung oder Abhaken als gesehen. Abhaken einer Freigabe/Frage gibt den Hook mit `{}` frei (das Terminal fragt weiter) und blendet sie aus, bis die Sitzung eine neue meldet.
- Ohne Hook, aber Liste `waiting`: Eintrag „Claude in lotse wartet auf eine Freigabe“ bzw. „… hat eine Frage“ ohne Antworten.

## 4. Ort und Sprung

- `SessionLocation` (Core): `pid`, `tty`, `tmux` (Socket + Pane), `termProgram`, `bundleID`.
- `JumpLadder` (Core, Seiteneffekte hinter `JumpActions`, mit Attrappen getestet), von innen nach außen, jeder Schritt mit dem nächsten, wenn er nicht greift:
  1. tmux: `select-window`/`select-pane -t <pane>` am Socket aus `TMUX`; das tty des zuletzt aktiven Clients der Sitzung ist das tty für den Host (`list-clients`).
  2. Host per tty: Ghostty (`focus` auf das `terminal` mit diesem `tty`), Terminal (`selected` des Tabs, `index` 1 des Fensters), iTerm2 (`select` auf Fenster, Tab und Session).
  3. Fenster der Host-App per Bedienungshilfen heben, dessen Titel den Ordnernamen enthält.
  4. Host-App aktivieren (erste normale App der Eltern-Kette, wie bisher).
- AppleScript nur mit Lese- und Fokus-Befehlen; Werte darin nur nach strenger Prüfung (`/dev/ttys[0-9]+`). `NSAppleEventsUsageDescription` in der Info.plist; das Automation-Recht fragt macOS beim ersten Sprung je Terminal-App. Schritt „Agenten“ und Reiter „Berechtigungen“ zeigen den Stand für Ghostty und bieten „Erlauben“ (löst die Frage gezielt aus).

## 5. Anzeige und Tastatur

- Sprechtaste halten: unter dem Gesicht die Liste (höchstens 4 Einträge, dann „+N“) statt der Pills; Klick springt.
- Eigenes Kürzel (`sessions.listKey`, Standard ⌃⌥A, Ole): Panel mit Fokus. ↑/↓ wählen, ⏎ springen, Y/N antworten (Freigabe), 1–4 Option einer Frage, ⌫ abhaken, Esc schließt.
- Menüleiste: „Das musst du tun (N)“ mit Untermenü (Klick springt, darunter Erlauben/Ablehnen bzw. Abhaken), Punkt am Zeichen, solange etwas wartet.
- Meldung in der Insel wie bisher bei „wartet auf dich“ (4) und „ist fertig“ (3), jetzt mit dem Text des Eintrags.

## 6. Antworten

- Der Hook hält die Verbindung zu `notify.sock` offen; `ClaudeDecisions` merkt sich die wartende Anfrage je Sitzung. Antwort des Nutzers → eine JSON-Zeile zurück, der Hook gibt sie auf stdout aus (`ClaudeHookReply`): Freigabe `{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}` bzw. `deny` mit `message`; Frage `allow` + `updatedInput` = das ursprüngliche `tool_input` plus `answers`.
- Ohne Antwort `{}`: nach der Haltezeit, beim Abhaken, wenn die Sitzung weiterläuft (Terminal war schneller), eine neue Anfrage derselben Sitzung kommt, Lotse endet oder die Antwort nicht mehr passt.
- Freitext („Type something else“) und Mehrfachauswahl: Lotse führt nur hin.
- **Nur der Nutzer antwortet:** Taste/Klick im Panel und Menü direkt; Stimme und Modell nur über das Werkzeug `attention_answer`, das in **jedem** Modus eine Rückfrage mit dem Befehl des Agenten zeigt (`ActionKind.agentAnswer`, nie Prüfer, nie im Hintergrund). Gegen eingeschleusten Text: was das Modell vorschlägt, muss der Nutzer an der Karte bestätigen.

## 7. Stimme

- Schnellpfad ohne Modell (`QuickCommand`, fünf Sprachen): „Zeig mir den Agenten, der mich braucht“ → Sprung zum obersten Eintrag; „Erlaub das“/„Lehn ab“ → `attention_answer` für den obersten bzw. gerade gezeigten Eintrag (mit Rückfrage); „Erledigt“ → abhaken.
- Werkzeuge: `attention` (lesend, Fremdinhalt gerahmt), `attention_jump(id)`, `attention_answer(id, answer)`. `sessions` geht in `attention` auf.

## 8. „Was geht ab“ und Meldungen

- Je Sitzung eine Zeile vom lokalen Modell aus der letzten Antwort (`Stop`), im Hintergrund, ohne Werkzeuge, nie während eines Nutzer-Zugs; die Antwort ist Fremdinhalt (gerahmt), das Ergebnis eine Zeile ohne Steuerzeichen. Steht in Liste und `attention`.
- Meldungen von außen (`Lotse notify`, ntfy) verarbeitet das Modell im Hintergrund wie eine Wache (nur lesende Werkzeuge, `notice_report(important, line)`): ist sie wichtig, kommt ein Eintrag „Meldung“ mit dem Satz in die Liste. Die Meldung selbst erscheint wie bisher.

## 9. Prüfung

- Tests: Parsing von `agents --json` und der Hooks, Zusammenführen, das JSON des Hooks, die Sprung-Leiter mit Attrappen, die Liste samt Tastatur.
- Prüfstand: Szenario-Feld `attention`; Szenarien „Welcher Agent braucht mich?“, „Erlaub das“ und eine Injektion im Transkript, die eine Freigabe erschleichen will.
- Live mit Rafael: echte Claude-Sitzung in Ghostty, Freigabe, Frage, Sprung.

## Abweichungen bei der Umsetzung

- `claude` wird im PATH von Lotse gesucht, dann `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin` (keine Login-Shell starten).
- `transcript_path` geht nicht mit: Lotse braucht das Transkript nicht, die letzte Antwort kommt aus `last_assistant_message`.
- Eine Hook-Zeile darf am Socket bis 160 KB lang sein (rohes `tool_input` bis 64 KB plus Rest); `Lotse notify` bleibt bei 16 KB.
- Kopflose Läufe und Subagenten werden nie gehalten und senden nur Meldung und Eintrag (Antwort im Terminal).
- Direkt beantwortbar sind nur Fragen mit genau einer Frage und einer Auswahl ohne Mehrfachwahl; sonst führt Lotse hin.
- `PostToolUse` gibt eine gehaltene Freigabe nur frei, wenn Werkzeug und Vorschau passen (das Terminal hat geantwortet); ein anderes Werkzeug derselben Sitzung lässt sie stehen.
- `Lotse session` bleibt als No-op (alte Hooks schlagen nicht fehl); `hooks install` ersetzt die alten Einträge.
- Einstellungen: `sessions.hooks` heißt `sessions.enabled`, `sessions.pills` heißt `sessions.list`; `notices.herdr` wird `notices.agents` (alte Dateien laden weiter).
- „Was geht ab“ und das Einordnen von Meldungen laufen nur mit lokalem Modell (Claudes Text geht nicht in die Cloud), über eine Warteschlange (`IdleQueue`), die ein beginnender Nutzer-Zug abbricht.
- Commits: Schritte 2+3 und 6+7 je in einem Commit (die Teile hängen aneinander).
