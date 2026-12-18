# Lotse: Meldungen, Sounds, App-Namen, Schnellpfad – Design-Nachtrag

Stand 2026-12-18. Ergänzt `2026-12-16-lotse-toolkit-design.md`. Der Plan (sieben Schritte) ist von Rafael abgenommen; alles mit „(Ole)“ ist eine Detail-Entscheidung beim Umsetzen und darf korrigiert werden.

## Warum

Lotse sitzt sowieso oben am Bildschirm. Dort sollen auch Meldungen von außen landen: ein Coding-Agent in herdr wartet auf eine Antwort oder ist fertig, ein Skript meldet sich per `Lotse notify`, ein Server schickt etwas über ntfy. Dazu zwei kleine Verbesserungen an `open`: gesprochene App-Namen sind selten exakt („chrome“, „vs code“), und „öffne Safari“ braucht kein Modell.

## Nicht-Ziele

- Meldungen lösen nie etwas aus: kein Modell-Zug, kein Werkzeug, kein Öffnen ohne Klick.
- Kein eigener HTTP-Server, kein TCP-Port; kein Lesen der macOS-Mitteilungszentrale.
- Der Schnellpfad kennt nur „öffne <App>“, keine weiteren Befehle.

## 1. Unscharfe App-Namen (`open`)

- Abgleich in Core (`AppNameMatch`, ohne AppKit, testbar): Kandidaten sind die `.app`-Bündel aus den bekannten Programmordnern (`Opener.appFolders`, nie Spotlight) samt angezeigtem (lokalisiertem) Namen, dazu laufende Apps. Reihenfolge: exakt → ohne Groß-/Kleinschreibung und Satzzeichen („vs code“ = „VS Code“) → Kurzform (gesprochener Name = letzte Wörter des App-Namens: „chrome“ → „Google Chrome“; kleine feste Liste für Fälle wie „vs code“ → „Visual Studio Code“) → Editierdistanz (bis 4 Zeichen keine, bis 8 eine, darüber zwei). Gibt eine Stufe genau eine App, gilt sie; mehrere auf derselben Stufe sind mehrdeutig.
- `Opening.resolve(app:)` liefert `.found(name)`, `.ambiguous([namen])` oder `.notFound(vorschläge)`. `OpenTools` löst vor dem Öffnen auf und öffnet den gefundenen Namen; die Rückfrage/Ankündigung nennt ihn schon. Fehler ans Modell über `ToolError.appNotFound` mit „Did you mean …?“ (höchstens drei Vorschläge).

## 2. Schnellpfad „öffne <App>“

- `QuickCommand` (Core) erkennt nur: Verb (öffne/öffnen/starte, open/launch, ouvre/lance, apri, abre) + Name, davor/danach höchstens „bitte“/„mal“/„please“, ein Artikel („den Finder“, „the Finder“, „l’…“) und das Wort „App“ werden abgestreift, Satzzeichen am Ende auch. Wörter aller fünf Sprachen gelten immer (wie die Rückfrage-Wörter).
- `AgentLoop` bekommt optional `resolveApp`. Passt der Name eindeutig (`.found`), läuft vor dem ersten Modellaufruf `open` mit genau diesem Namen über den `ToolExecutor` (Ankündigung/Rückfrage, Fremdinhalt-Marke, Beleg wie sonst), dazu Protokollzeilen `tool` und `assistant`, der Verlauf bekommt Nutzertext und Antwort. Antwort fest und kurz in der Antwortsprache: „„Google Chrome“ ist offen.“ bzw. bei Fehler/Ablehnung „„X“ wurde nicht geöffnet.“ Sonst (mehrdeutig, unbekannt, kein Muster) normal zum Modell.
- Ohne `resolveApp` (Tests, ältere Aufrufer) ist der Schnellpfad aus.
- Prüfstand (Ole): **an**, mit einer festen Liste von Demo-Apps im `RecordingOpener` (Safari, Google Chrome, Mail, Kalender/Calendar, Notizen/Notes, Finder, Ghostty, Visual Studio Code, Systemeinstellungen). So misst der Prüfstand denselben Weg wie die App: „Öffne den Tracker“ (keine App) geht weiter ans Modell, „Öffne Chrome“ läuft ohne Modell. Neues Szenario `oeffne-chrome`.

## 3. Meldungen (Core)

- `Notice`: Quelle (kurz, `[a-z0-9._-]`, höchstens 24 Zeichen), Titel (80), Text (300), Priorität 1–5 wie ntfy, Link (nur http/https mit Host, ohne Anmeldedaten, höchstens 2000 Zeichen; sonst fällt er weg), Zeit, Anzahl (zusammengefasste Wiederholungen). Titel und Text gehen durch `ForeignText.line` (eine Zeile, gekürzt, maskiert) und `ChangeText.visible` nicht: es reicht die Zeile, die Insel zeigt sie als Text.
- `NoticeCenter` (Lock, Sendable): prüft und kürzt, verwirft unter der Mindest-Priorität, Rate-Limit je Quelle (8 je Minute; was darüber kommt, fällt weg und wird einmal geloggt), fasst Gleiches (Quelle+Titel+Text) innerhalb einer Minute zusammen (Anzahl hoch, keine zweite Anzeige; länger hieße: ein Agent, der fünf Minuten später wieder wartet, bliebe stumm). Liste: dringende (Priorität ≥ 4) bleiben, bis man sie abhakt (höchstens 50); normale höchstens die letzten 20. Abhaken einzeln oder alle.
- Nie Modell-Zug oder Werkzeug. Verlauf beim Anzeigen als Lotse-Nachricht mit Marke Fremdinhalt: „[Meldung claude] Titel: Text“, damit „was kam gerade?“ geht (`ConversationHistory.recordNotice`, wie Wachen).

## 4. Quellen

- **herdr** (`HerdrClient`, `HerdrFeed`): Unix-Socket `~/.config/herdr/herdr.sock` (bzw. `HERDR_SOCKET_PATH`), Zeilen-JSON `{"id","method","params"}`; je Anfrage eine Verbindung (nachgestellt: ein zweiter Request auf derselben Verbindung schließt sie). Ablauf: `agent.list` → Namen je Pane (`terminal_title_stripped`, sonst letzter Ordner von `cwd`, sonst `agent`) → eine zweite Verbindung `events.subscribe` mit je Pane `pane.agent_status_changed` (das Schema verlangt `pane_id`) plus `pane.agent_detected`, `pane.created`, `pane.closed`. Ein Ereignis der letzten drei oder ein Verbindungsende → neu auflisten und abonnieren (Backoff 1 s … 60 s; fehlt der Socket, alle 60 s still neu versuchen). `blocked` → Priorität 4 „wartet auf dich“, `done` → 3 „ist fertig“; beides einzeln abschaltbar. Quelle ist der Agent (`claude`), Titel der Pane-Name.
- **`Lotse notify`** (`NotifyCommand`, `NoticeSocket`): `Lotse notify --title … --text … [--priority 1-5] [--source x] [--url …]`, gleiches Binary ohne App, englische Ausgabe. Unix-Socket `~/.lotse/state/notify.sock` (Ordner 0700, Socket 0600, nur Peers mit derselben Nutzer-ID per `getpeereid`), eine JSON-Zeile hin (höchstens 16 KB), `{"ok":true}` zurück. Läuft Lotse nicht: Hinweis auf stderr, Exit 0 (ein Hook soll nie scheitern). Liegt am Pfad schon ein Socket, auf dem niemand antwortet, wird er ersetzt; antwortet einer (zweite Lotse), bleibt er; eine Datei, die kein Socket ist, wird nie gelöscht.
- **ntfy** (`NtfyFeed`): `GET <server>/<topic>/json`, Zeile je Ereignis, nur `event == "message"`; nach Abbruch neu verbinden mit `?since=<letzte id>` (sonst `since=<Startzeit>`), Backoff 1 s … 60 s. HTTP-Regeln wie `VoiceClient`: nur https, http nur im eigenen Netz (`VoiceEndpoint.isLocalNetwork`), keine Anmeldedaten in der Adresse, keiner Umleitung folgen, keine Cookies, Zeile höchstens 64 KB. Token `LOTSE_NTFY_TOKEN` aus dem Schlüsselbund, nur über https oder im eigenen Netz. Adresse (Server + Topic, eingeschaltet) ist Teil des bestätigten Stands: von außen gesetzt oder geändert = Lockerung wie ein Sprach-Endpunkt (`newNoticeFeed`, `PendingRelaxation.noticeFeed`), wartet auf „Übernehmen“; ausschalten gilt sofort, im Reiter Gesetztes gilt als bestätigt. herdr und `Lotse notify` sind lokal und keine Lockerung (Ole).

## 5. Anzeige und Sounds

- Eine Warteschlange für Insel-Meldungen (Wachen und Meldungen): angezeigt nur, wenn die Insel ruht. Neuer Insel-Zustand `.notice(id, title, text, link)`; Kopfzeile „claude · Pane-Name“ (dringend: „Dringend · …“), darunter der Text, rechts „Öffnen“ nur mit Link (wie „Stopp“: das Panel nimmt nur über dem Knopf Klicks an). Der Knopf öffnet im Standardbrowser (`Opener.open(url:)`).
- Ton beim Anzeigen (also nie, während der Nutzer spricht oder Lotse arbeitet): Systemklänge aus `/System/Library/Sounds` per `NSSound(named:)`, „Kein Ton“, getrennt normal/dringend (Standard Glass/Hero, Ole), Probehören im Reiter.
- Vorlesen nur, wenn im Reiter eingeschaltet (Standard aus) und Vorlesen überhaupt an ist.
- Menüleiste: „Meldungen (N)“ bzw. „Meldungen (N dringend)“ mit Untermenü (dringende oben mit „Abhaken“, darunter die letzten normalen; Klick auf eine Zeile mit Link öffnet ihn; „Alle abhaken“ leert die Liste). Punkt am Menüleisten-Zeichen, solange Dringendes offen ist.

## 6. Einstellungen

- `Settings.notices` (`NoticeSettings`): `herdr {enabled, blocked, done}`, `notify {enabled}`, `ntfy {enabled, server, topic}`, `minPriority`, `sound`, `urgentSound`, `speak`. Standard: herdr und notify an, ntfy aus (Ole: lokal und nur Anzeige).
- Reiter „Meldungen“ nach „Stimme“ (`SettingsTab.notices`, `SettingsTools.tabs` mit); Testmeldung per Knopf. Toolbar-Breite neu prüfen (zwölf Reiter).

## 7. Prüfung

- Tests: `AppNameMatch`, `QuickCommand`, Schnellpfad im `AgentLoop`, `NoticeCenter`, Socket-Server/CLI gegen einen Temp-Ordner, herdr gegen einen eigenen Unix-Socket-Fake, ntfy gegen `LocalHTTPServer`, Lockerung im bestätigten Stand.
- `make eval` vor und nach dem Schnellpfad.
