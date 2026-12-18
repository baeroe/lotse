# Lotse: Sitzungen und Agenten-Pills – Design-Nachtrag

Stand 2026-12-18. Ergänzt `2026-12-18-lotse-meldungen-design.md`. Der Plan (sieben Schritte) ist von Rafael abgenommen; alles mit „(Ole)“ ist eine Detail-Entscheidung beim Umsetzen und darf korrigiert werden.

## Warum

Die Meldungen sagen, wenn ein Coding-Agent wartet oder fertig ist. Was fehlt, ist der Überblick: welche Agenten laufen gerade, wo, in welchem Zustand, und ein schneller Sprung dorthin. Lotse kennt die Agenten aus herdr schon; dazu kommen Agenten außerhalb von herdr (Hooks in Claude Code, Codex, pi) und laufende Prozesse ohne Hooks.

## Nicht-Ziele

- Sitzungen lösen nie etwas aus: kein Modell-Zug, kein Werkzeug, kein Tippen in ein Terminal. Ein Klick auf eine Pill holt nur das Fenster nach vorn.
- Keine Kontextzeile mit Sitzungen (Namen sind Fremdinhalt); das Modell fragt bei Bedarf `sessions`.
- Kein TCP-Port; Hooks reden über denselben Unix-Socket wie `Lotse notify`.
- Lotse ändert fremde Konfigurationen nur auf ausdrücklichen Befehl (`Lotse hooks install`, Knopf im Reiter, Onboarding-Schalter), nie still.

## 1. Sitzungen in Core (`Sources/LotseCore/Sessions`)

- `AgentSession`: `id`, `agent` (klein, `[a-z0-9._-]` wie `Notice.source`: `claude`, `codex`, `pi`, …), `name` (Fremdinhalt: eine Zeile, Unsichtbares raus, höchstens 60 Zeichen), `folder` (Pfad, höchstens 300 Zeichen, eine Zeile), `state`, `changed` (letzter Zustandswechsel), `seen` (letztes Lebenszeichen), `sources` (herdr, hook, process), `pane` (herdr-Pane) und `pid`.
- Zustände: `working`, `waiting`, `done`, `idle`, `unknown`. `idle` ist neu gegenüber dem Plan (Ole): herdr kennt es (gesehen/bereit), und ein Hook beim Sitzungsstart soll weder „arbeitet“ noch „fertig“ behaupten.
- `SessionBook` (Lock, Sendable) führt je Quelle eigene Einträge und zeigt sie zusammengeführt:
  - Hook-Eintrag mit `pane` (der Befehl liest `HERDR_PANE_ID` selbst) gehört zur herdr-Sitzung dieses Panes.
  - Prozess-Eintrag fällt weg, wenn ein Hook dieselbe PID meldet; sonst gehört er zu einer herdr-Sitzung mit demselben Agenten und Ordner (eins zu eins), sonst steht er allein mit Zustand `unknown`.
  - Zusammengeführt gilt der Zustand mit dem jüngsten Wechsel; Name aus herdr vor Hook vor Ordnername.
- Reihenfolge (Pills, Menü, Werkzeug): wartende, arbeitende, fertige, bereite, unbekannte; je Gruppe jüngster Wechsel zuerst.
- Aufräumen: herdr-Einträge verschwinden mit dem Pane (neue Liste), Hook-Einträge mit `ended`, mit PID sofort, wenn der Prozess endet (Prüfung bei jedem Prozess-Lauf), ohne PID nach 6 h ohne Lebenszeichen. Höchstens 64 Sitzungen; darüber fällt die älteste ohne Lebenszeichen weg.
- Meldungen entstehen aus Zustandswechseln der zusammengeführten Sitzung: nach `waiting` → „wartet auf dich“ (Priorität 4), nach `done` → „ist fertig“ (3), Quelle der Agent, Titel der Name. Kein Wechsel (gleicher Zustand), keine Meldung: meldet herdr und ein Hook dasselbe Warten, kommt es einmal. Eine neue Sitzung aus einer Liste (herdr `agent.list`, Prozess-Lauf) meldet nichts; aus einem Ereignis (herdr-Ereignis, Hook) zählt „vorher nichts“ als Wechsel. Die Schalter „Wartet auf dich“/„Ist fertig“ (`notices.herdr.blocked`/`done`) gelten für alle Quellen. Texte und Dringlichkeit wie bisher.

## 2. Quellen

- **herdr** (`HerdrFeed`): wie bisher `agent.list` + Abo je Pane, liefert aber Sitzungen ins Buch (`herdrSnapshot`, `herdrStatus`); herdr-Status `blocked` → `waiting`, sonst gleich. Taucht ein Pane erst im Ereignis auf, wird neu gelistet, der neue Eintrag aber ohne Zustand (sonst wäre das Ereignis kein Wechsel mehr). Der Feed ruft keine Meldungen mehr selbst; die Meldungen kommen aus dem Buch.
- **Hooks** (`Lotse session`): `Lotse session --agent <a> --state working|waiting|done|idle|ended [--id <id>] [--name <n>] [--cwd <pfad>] [--pid <n>] [--pane <id>] [--hook-input]`. `--hook-input` liest das Hook-JSON von stdin (höchstens 64 KB; `session_id` → `--id`, `cwd` → `--cwd`, Rest ignoriert). Ohne `--id` gilt `pid-<pid>`; ohne `--pane` nimmt der Befehl `HERDR_PANE_ID`, wenn `HERDR_ENV=1`. Strenge Prüfung (Agent wie `Notice.source`, `id` höchstens 128 Zeichen `[A-Za-z0-9._:-]`, Name 200 und Ordner 1000 Zeichen vor dem Kürzen, PID 1…99 999 999). Gleicher Socket wie `Lotse notify`, Zeile `{"session": {…}}`. Antwort und Exit wie `notify`; läuft Lotse nicht oder ist der Fehler eine Eingabe von außen, Exit 0 mit Hinweis auf stderr, nie stdout (ein Hook darf den Agenten nie aufhalten: Exit 2 hieße bei `Stop` „weiterarbeiten“).
- **Prozesse** (`ProcessScan`): beim Start und alle 30 s alle Prozesse des Nutzers über libproc (`proc_listallpids`, `proc_pidinfo` für Eltern-PID und Ordner `PROC_PIDVNODEPATHINFO`) und `sysctl KERN_PROCARGS2` für die Argumente, ohne Shell und ohne `ps`. Erkannt (`AgentProcess.match`, testbar ohne Prozesse): `argv[0]`-Name `claude`, `codex`, `pi` oder Pfad unter `…/claude/versions/`; `node`/`bun` mit einem Skript `…/bin/codex`, `…/bin/pi`, `@openai/codex`, `pi-coding-agent`. Ein Treffer, dessen Eltern-Prozess derselbe Agent ist, zählt nicht (Unterprozesse). Abschaltbar (`sessions.processes`).

## 3. Hooks einrichten (`HookInstaller`, `Lotse hooks install|uninstall|status <agent>`)

Arbeitet immer auf einem übergebenen Home-Ordner (Tests: Temp-Ordner). Vor jeder Änderung eine Kopie der fremden Datei nach `~/.lotse/backups/hooks/<agent>-<JJJJMMTT-HHMMSS>-<datei>`; idempotent (zweites Einrichten ändert nichts); eigene Einträge tragen die Marke `# lotse-session-hook` im Befehl bzw. eine Kopfzeile; Entfernen nimmt nur sie weg; eine unlesbare oder kaputte Datei wird nie beschrieben. Geschrieben wird daneben und dann umbenannt (Rechte bleiben); eine Verknüpfung (z. B. Dotfiles) wird nicht ersetzt, sondern ihr Ziel.

Befehl je Ereignis (POSIX-sh, Claude Code und Codex führen ihn über eine Shell aus): `[ -x '<Lotse>' ] && '<Lotse>' session --agent claude --state working --pid "$PPID" --hook-input >/dev/null 2>&1 || true # lotse-session-hook`. `$PPID` ist in dieser Shell der Agent selbst; damit führt das Buch Hook und Prozess zusammen und räumt auf, wenn er endet.

- **Claude Code** (`~/.claude/settings.json`, Schlüssel `hooks`): `UserPromptSubmit` → working, `PostToolUse` (alle Werkzeuge) → working (zurück aus „wartet“ nach einer Freigabe), `Notification` mit Matcher `permission_prompt|elicitation_dialog` → waiting, `Stop` → done, `SessionStart` → idle, `SessionEnd` → ended. Andere Einträge (herdr, rtk) bleiben unberührt. Die Datei wird mit sortierten Schlüsseln neu geschrieben (JSON ohne Reihenfolge; die Kopie hält das Original).
- **Codex** (`~/.codex/hooks.json`, gleiches Format): `UserPromptSubmit` und `PostToolUse` → working, `PermissionRequest` → waiting, `Stop` → done, `SessionStart` → idle, `SessionEnd` → ended. Abweichung vom Plan (`notify` in `config.toml`, Ole): `notify` nimmt nur ein Programm (ein vorhandenes müsste ersetzt werden) und meldet nur „Zug fertig“; `hooks.json` ist zusätzlich und kennt alle Zustände. `config.toml` wird nur gelesen: steht dort `hooks = false` unter `[features]`, meldet der Status das. Codex verlangt, neue Hooks einmal in `/hooks` zu bestätigen; der Status sagt es.
- **pi** (`~/.pi/agent/extensions/lotse-session.ts`, pi lädt den Ordner selbst): eigene Datei mit Kopfzeile `// lotse-session-hook`, ruft Lotse per `execFile` ohne Shell (`session_start` im TUI → idle, `agent_start` → working, `agent_settled` → done, `session_shutdown` → ended). Eine fremde Datei gleichen Namens wird nie überschrieben.
- Status je Agent: `missing` (Agent nicht da), `off`, `on`, `outdated` (eigene Einträge mit anderem Lotse-Pfad oder anderem Inhalt: „Einrichten“ ersetzt sie), `broken` (Datei unlesbar/kein JSON-Objekt) samt Hinweis.
- Doku: `docs/sessions.md` mit den genauen Einträgen je Agent.

## 4. Pills in der Insel

- Sichtbar (`SessionPills.shown`): Schalter `sessions.pills` an, Sitzungen da, und Zuhören ohne offene Rückfrage oder in Ruhe angetippt. Beim Loslassen (Erkennen, Arbeiten) weg. Maße im Insel-Entwurf (`docs/design/island/SWIFT.md`, „Pills“).
- Antippen (Ole): nur wenn die Insel ruht; über einer Antwort, Meldung oder während eines Zugs tut es nichts (die Blase stünde im Weg). Was die Insel dann zeigt, beendet es.
- Reihen bis 540 pt (Ole, breiter als die Blase): drei lange Namen in einer Reihe, acht Sitzungen in zwei Reihen.
- Klick (Ole): verwirft eine laufende Aufnahme (wer klickt, wollte springen), dann `pane.focus` und die erste normale App in der Eltern-Kette des Agenten, bei herdr ohne PID die eines `herdr`-Prozesses (`SessionJump`, aktiviert über `NSWorkspace.openApplication`, weil eine App ohne Fokus eine andere sonst nicht nach vorn holen darf). Das Panel nimmt nur über den Pills Klicks an.

## 5. Werkzeug `sessions`

- Eingebaut, lesend (`readOnly`, Art `look`), ohne Argumente. Ergebnis Fremdinhalt (Namen und Ordner kommen von außen, `ForeignText.line`), gleiche Reihenfolge wie die Pills: `1. claude "lotse Meldungen" – waiting for you since 21:50, folder "~/development/lotse"`. Ohne Sitzungen: „No agent sessions known.“ plus, welche Quellen aus sind.
- Prüfstand: Szenario-Feld `sessions` (Liste von `{agent, name, folder, state, minutes}`), feste Uhr der Sandbox; Szenario `agenten-status` („Was machen meine Agenten?“).

## 6. Onboarding und Reiter

- Core: `AgentDetection.installed(home:path:)` erkennt Claude Code, Codex und pi an `~/.claude`, `~/.codex`, `~/.pi` oder dem Befehl im PATH (`ShellEnvironment`-PATH der Login-Shell).
- Reiter „Meldungen“ bekommt den Abschnitt „Agenten“ (Ole, statt eines dreizehnten Reiters): Prozesse erkennen an/aus, Pills an/aus, je Agent Hook-Status mit „Einrichten“/„Entfernen“ und Hinweis. Erkannte Agenten nur im PATH stehen dort mit „Nicht gefunden“.
- Onboarding (Ole): Lotse hatte keinen Einrichtungsablauf, nur das Fenster „Berechtigungen“. Darum ein eigenes Fenster „Agenten“ (`AgentsSetupView`) beim ersten Start für dieses Zuhause (`ApprovedState.firstStart`), nur wenn ein Agent erkannt ist: herdr-Zeile, je Agent ein Schalter (Hooks einrichten/entfernen, gleiche Logik wie im Reiter), „Später“ und „Fertig“. „Fertig“ führt die Pills 8 s mit Hinweis „Halte ⌥ rechts, …“ vor, auch ohne Sitzungen.
- Home für Hooks und Erkennung: `AgentDetection.userHome` (gesetztes absolutes `HOME`, sonst das des Kontos); vorher las `Lotse hooks` immer das echte Home.
- `Settings.sessions`: `processes` (Standard an), `pills` (an). Lokal und nur Anzeige, darum keine Lockerung im bestätigten Stand (Ole).

## 7. Prüfung

- Tests: Buch (Zusammenführen, Reihenfolge, Meldungen aus Wechseln, Aufräumen), herdr gegen `FakeHerdr`, `Lotse session` gegen Socket im Temp-Ordner, Prozess-Erkennung an Argumentlisten und am eigenen Prozess, Installer nur in Temp-Ordnern, Werkzeug, Erkennung der Agenten.
- `make eval` vor und nach dem Werkzeug.
