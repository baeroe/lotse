# Insel-Entwurf: Machbarkeit in Swift

Der Entwurf in `index.html` lässt sich mit SwiftUI im bestehenden `NSPanel` bauen, ohne Metal und ohne neue Abhängigkeit. Teuer ist nicht das Zeichnen, sondern drei Dinge im Datenfluss: Zwischentext für den Endpunkt, vorläufiger Antworttext mit Umbruch, und die Rückfrage als strukturierte Karte. Geprüft ist nur der Entwurf im Browser (Chromium); kein Swift wurde geschrieben oder gebaut. Was ich über SwiftUI annehme, ohne es ausprobiert zu haben, steht unter „Nicht geprüft".

## Was der Entwurf festlegt

| | Wert |
|---|---|
| Lage | frei schwebend, mittig unter Notch bzw. Menüleiste, nicht an die Notch angebunden |
| Ruhe | Glaspunkt 8 pt, 2 pt unter der Leiste; „ohne Rückfragen" mit Bernstein-Rand |
| Indikator | ein einziges Element, 68 pt beim Zuhören und Erkennen, sonst 48 pt, Oberkante 6 pt unter der Leiste; keine Fläche dahinter, nichts darunter (keine Linie, keine Ringe); die Stimme zeigt sich nur in ihm selbst |
| Textblase | nur wenn Text da ist; so breit wie ihr Inhalt, höchstens 420 pt; höchstens 280 pt hoch; Ecken 20 pt (eine Zeile wird zur Pille) |
| Abstand Indikator → Blase | 12 pt |
| Mitgeschriebenes | 17/23 pt, höchstens 3 Zeilen, die neuesten Worte bleiben unten, oben blendet es aus; unsichere Worte gedämpft |
| Frage über der Antwort | 12/16 pt, gedämpft, höchstens 2 Zeilen |
| Antwort | 15/21 → 14/20 → 13/18 → 12/17 pt in ganzen Schritten, sobald 280 pt erreicht sind; darunter wird auf ganze Zeilen gekürzt, das Ende blendet aus, darunter steht „Antwort gekürzt" |
| Feder | `spring(response: 0.38, dampingFraction: 0.86)` für Größe der Blase und des Indikators; Inhalt blendet nur über (Deckkraft) |
| Größte Gesamthöhe | 37 (Notch) + 6 + 48 + 12 + 280 = 383 pt, dazu rund 60 pt Schatten |

Nicht an die Notch angebunden, weil das nur in Schwarz ohne Glas ginge, die Menüleiste verdeckte und auf Bildschirmen ohne Notch nichts zum Anbinden da ist. Ohne Notch (externer Bildschirm, älteres Gerät) sitzt alles 6 pt unter der 24 pt hohen Menüleiste; heute liegt die Pille dort mit `pillGap 8` teilweise in der Leiste.

## Ist-Stand, auf den das aufsetzt

- `Sources/LotseMac/Island/IslandPanel.swift`: Panel randlos, `nonactivatingPanel`, Ebene Bildschirmschoner + 1, `backgroundColor = .clear`, `isOpaque = false`, `hasShadow = false`, `ignoresMouseEvents = true`; feste Größe 640 pt × 40 % der Bildschirmhöhe. Klicks nimmt es nur an, solange der Zeiger über dem Rahmen von „Stopp" steht (Abfrage alle 50 ms).
- `IslandView.swift`: eine Form, die zwischen festen Größen morpht (`spring(response: 0.35, dampingFraction: 0.85)`, nur bei Wechsel von `kind`), `.ultraThinMaterial` plus Tönung. Arbeitstext einzeilig mit `.truncationMode(.head)`, Antwortkarte mit `lineLimit`.
- `Echolot.swift`: `Canvas` in `TimelineView(.animation(paused:))`, Zustand in einer Box außerhalb von SwiftUI. Das Muster bleibt, nur der Inhalt wird ersetzt. Die Palette (`EcholotPalette`) bleibt, dazu kommen die drei Seefarben aus `indicators.js` (`TONES`).
- Pegel: ein RMS-Wert je Tap-Puffer (`installTap`, 4096 Frames, bei 48 kHz rund 12 Werte/s), als `TranscriptUpdate.level` über `IslandEvent.transcript(_, level:)` in `IslandMode.listening(transcript:level:)`.

## Bau je Element

### Panel, Durchklicken, Schatten

Das Panel bleibt, wie es ist: fest groß, durchsichtig, klickt durch. Die Fläche um den Indikator ist einfach leerer, durchsichtiger Fensterinhalt; dafür ist nichts zu tun, weil das ganze Panel Mausereignisse ignoriert. „Stopp" sitzt jetzt in der ersten Zeile der Blase; sein Rahmen wird wie heute gemeldet und abgefragt.

Zwei Änderungen am Panel:

- Höhe: 40 % reichen auf einem 13-Zoll-Bildschirm (956 pt hoch → 382 pt) nicht für 383 pt plus Schatten. Vorschlag: feste 460 pt, begrenzt auf die Bildschirmhöhe. Die Breite 640 reicht (420 pt Blase plus Schatten, 260 pt Zeichenfläche des Indikators).
- Den Rahmen des Panels nicht animieren. Es bleibt fest, animiert wird nur der SwiftUI-Inhalt. Ein animierter Fensterrahmen läuft über den Fensterserver, ruckelt gegen die SwiftUI-Feder und bringt nichts, weil das Panel ohnehin durchklickt.

Der Schatten der Blase ist ein SwiftUI-`shadow` an einer eigenen gefüllten Form unter dem Material (nicht am Material selbst). `hasShadow` des Fensters bleibt aus: Ein Fensterschatten folgt der Deckkraft des Inhalts und müsste bei jeder Größenänderung mit `invalidateShadow()` neu berechnet werden.

### Indikator

`Canvas` in `TimelineView(.animation(minimumInterval:paused:))`, Zustand (Pose, Phase, Pegelfolger, Pegelverlauf) in einer Box wie heute `TraceBox`. Alle Zeichenaufrufe im Entwurf gibt es in `GraphicsContext` eins zu eins: Pfade, Kreise, Ellipsen, lineare und radiale Verläufe, Deckkraft, Beschneiden, additives Mischen (`blendMode = .plusLighter` in einem `drawLayer`). Kein Weichzeichner, kein Shader: Schein und weiche Kanten sind radiale Verläufe. Das war Absicht, `blur` in einem Canvas-Filter rechnet jedes Bild neu und ist das Einzige, was hier spürbar kosten würde.

Metal oder SwiftUI-Shader (`colorEffect`, `layerEffect`) braucht der Entwurf nicht. Ich rate davon ab: Sie verlangen eine kompilierte Metal-Bibliothek im Bundle, und ob `swift build` die erzeugt, ist nicht geprüft.

Eingaben sind nur Zeit und der eine Pegelwert. Daraus rechnet die Ansicht selbst:

- drei Folger (schnell, mittel, langsam) für die drei Wellenlagen,
- einen Verlauf der letzten Drittelsekunde (20 Werte bei 60 Bildern/s) für alles, was die Stimme um den Ring wandern lässt.

Mehr Daten vom Mikrofon braucht der Indikator nicht, auch kein Spektrum. Besser wäre nur eine höhere Rate: Im Entwurf lässt sich 12/s gegen 47/s umschalten. Mit 12/s wirkt der Einsatz einer Silbe bis zu 85 ms verspätet, die Glättung macht es weich, aber träger. Weg dahin: beim `installTap` 1024 Frames anfordern und messen, ob das System das einhält; sonst den Puffer im Tap in vier Teile zerlegen und vier Werte liefern.

Größe: Der Indikator wechselt zwischen 8 pt (Punkt), 48 und 68 pt. Der Radius ist Parameter der Zeichnung. Am saubersten als `Animatable`-Ansicht mit `animatableData = radius`, die den Canvas enthält; dann interpoliert SwiftUI den Radius mit derselben Feder wie die Blase. `scaleEffect` wäre einfacher, skaliert aber ein fertiges Bild und wird unscharf.

Bildrate: 60 beim Zuhören, 30 beim Erkennen und Arbeiten, pausiert bei Antwort, Fehler und Wache (nach dem Einschwingen steht das Bild; alle 4,6 s kommt ein Lidschlag dazu). Die Rückfrage blinkt, solange sie offen ist, also potenziell minutenlang: dort 20–30 Bilder/s oder das Blinken als Deckkraft-Animation von SwiftUI über einem stehenden Bild, dann zeichnet die App gar nicht. „Bewegung reduzieren": nichts wandert, beim Zuhören folgt nur die Helligkeit dem Pegel.

Über hellen Fenstern: Echtes additives Licht auf den Schreibtisch gibt es nicht, ein Fenster wird immer normal über den Hintergrund gelegt. Leuchten kann eine Form also nur auf etwas Dunklem, das sie selbst mitbringt. Darum sitzt die Form auf einem weichen dunklen Grund; Linien außerhalb (die Bögen der Wache) und die Ringe selbst haben eine dunkle Unterlage. Auf dunklem Hintergrund sieht man davon nichts.

Es gibt nur noch eine Form, „Ringwelle mit Gesicht“ (Zeichenfläche 260 × 140 pt); die übrigen Varianten des Entwurfs (Kugeln, Band, Lichtkranz, Echo, ohne Gesicht) sind entfallen, ebenso die Auswahl in den Einstellungen.

| Teil | Zeichnung je Bild | Hinweis für Swift |
|---|---|---|
| Ringwelle | 3 verflochtene, geschlossene Ringpfade mit je 72 Stützpunkten, je einmal dunkel und einmal additiv gezogen, Ringschein als radialer Verlauf, beim Arbeiten ein umlaufender Lichtpunkt | 6 Pfadstriche mit zusammen rund 430 Segmenten; weit unter dem, was ein Canvas bei 60 Bildern/s schafft. 48 Stützpunkte reichen bei 48 pt |
| Ringwelle mit Gesicht | die Ringwelle, dazu zwei Augen (Ellipsen mit kleinem Schein) und ein Mund (eine quadratische Kurve, bei der Rückfrage eine kleine Ellipse) | 2 Ellipsen, 2 radiale Verläufe, 1 Kurve: kostet neben den Ringen nichts. Der Ausdruck ist kein Bildwechsel, sondern rund zehn Zahlen (Augenhöhe und -breite, Blick x/y, Lid, Neigung, Mundbreite, Mundbogen, Anteil „o"), gemischt aus den geglätteten Anteilen der Zustände; Übergänge entstehen so von selbst. In Swift dieselben Zahlen in der Zustands-Box je Bild nachführen und im selben Canvas zeichnen, keine eigenen Views je Auge. Der Lidschlag (160 ms alle 4,6 s) ist die einzige Bewegung in Ruhe: dafür den `TimelineView` nicht durchlaufen lassen, sondern nur für das kurze Fenster wecken (eigener Zeitplan oder ein Timer, der `paused` für 0,3 s aufhebt). „Bewegung reduzieren": kein Lidschlag, kein wandernder Blick, der Ausdruck je Zustand bleibt |

Die Bögen über dem Indikator bei einer Wache sind geblieben; sie sind das Einzige außerhalb der Form.

### Textblase

Eine Ansicht, die es nur mit Text gibt: beim Zuhören ohne Worte, in Ruhe und beim Schließen ist sie nicht da.

- Größe: Der Inhalt wird in seiner Zielgröße gesetzt (`fixedSize` senkrecht, `frame(maxWidth: 388)` plus Innenabstand), seine Größe per `onGeometryChange` gemessen, die Blase bekommt `frame(width: w, height: min(h, 280))` mit `.animation(spring, value: size)` und schneidet zu (`clipShape`). So bricht der Text während der Feder nicht bei jedem Bild neu um; im Entwurf ist es genauso gebaut.
- Erscheinen und Verschwinden: `if hasText { … }.transition(.opacity)`; beim Verschwinden zieht sich die Blase zugleich auf 40 × 14 pt unter den Indikator zurück.
- Glas: `.ultraThinMaterial` in der Form, darüber die Tönung wie heute. Der Entwurf nutzt `backdrop-filter: blur(30px) saturate(1.7)`; Radius und Sättigung des Materials lassen sich in SwiftUI nicht einstellen, der Eindruck wird also etwas abweichen. `glassEffect` wäre eine Alternative, im nicht aktivierenden Panel aber nicht geprüft.
- Kosten: Das Material weichzeichnet, was hinter der Blase liegt; das zahlt der Fensterserver und nur, wenn sich Hintergrund oder Rahmen ändern. Der Schatten wird bei jeder Größenänderung neu gerechnet, das sind beim Strömen wenige Federn von 0,4 s je neuer Zeile.

### Text

- Mitgeschriebenes: `Text(fest) + Text(unsicher).foregroundStyle(muted)`. Für „die letzten drei Zeilen, Ende sichtbar" taugt `.truncationMode(.head)` bei mehreren Zeilen nicht. Stattdessen den ganzen Text setzen, in einen Rahmen mit `maxHeight: 69` unten ausgerichtet stellen, beschneiden und oben mit einem Verlauf maskieren, sobald er überläuft.
- Antwort mit schrumpfender Schrift: `ViewThatFits(in: .vertical)` mit vier Fassungen desselben Texts (15, 14, 13, 12 pt) und einer fünften, gekürzten (12 pt, beschnitten auf ganze Zeilen, Maske unten, Zeile „Antwort gekürzt"). `minimumScaleFactor` passt nicht: Es skaliert stufenlos, bricht dabei laufend neu um und kürzt am Ende trotzdem mit „…". Weil die Antwort beim Strömen nur wächst, wird die Schrift dabei von selbst nie wieder größer. Der Wechsel der Stufe bricht neu um; im Entwurf blendet der Text dabei kurz über (`contentTransition(.opacity)` oder `id(stufe)` mit `.transition(.opacity)`).
- Alternative, falls `ViewThatFits` beim Strömen flackert: eine reine Funktion „Text, Breite, Höchsthöhe → Stufe, gekürzt ja/nein" mit `NSAttributedString.boundingRect`, die sich ohne Oberfläche testen lässt.
- Was über 12 pt hinaus nicht passt, zeigt die Insel nicht. Die ganze Antwort wird vorgelesen und steht im Verlauf.

### Rückfrage

Die Karte zeigt: die Frage des Nutzers (klein), eine menschliche Zeile („Ticket anlegen: „Speichern schlägt fehl" in tracker?"), darunter gedämpft Werkzeugname und Grund, dann die Argumente als Liste, zuletzt die Tastenzeile.

- Die menschliche Zeile muss weiter von Lotse kommen (`ActionDescription.summary`), nie aus Modelltext.
- Die Argumente sind immer sichtbar und nicht einklappbar. Die Insel klickt durch, es gäbe keinen Weg, sie aufzuklappen, und versteckte Argumente wären eine Sicherheitslücke. Sie sind nur zurückgenommen (kleiner, im eigenen Kasten).
- Der Entwurf kürzt lange Werte am Ende (mehr kann CSS nicht). In Swift bitte wie heute in der Mitte kürzen (`lineLimit(2)`, `.truncationMode(.middle)`), damit Anfang und Ende eines Werts sichtbar bleiben.
- Antwortet man per Sprache, bleibt die Karte stehen, der Indikator bleibt bernsteinfarben und hört zu, die Tastenzeile wird zur Zeile mit dem Gesagten.

### Pills der Agenten-Sitzungen (umgesetzt)

Szenen „Pills, …“ im Entwurf; umgesetzt in `PillsView.swift` (Pill, Reihen-Layout `CenteredRows`), Sichtbarkeit in Core (`SessionPills.shown`, `shortName`), Zustand in `IslandModel` (`sessions`, `pillsEnabled`, `tapPills`, `pillHint`).

| | Wert |
|---|---|
| Wann | beim Halten der Sprechtaste (Zuhören ohne offene Rückfrage); kurz angetippt in Ruhe 3 s (`SessionPills.tapSeconds`); beim Loslassen weg; ohne Sitzungen oder mit Schalter aus nie |
| Lage | 10 pt unter dem Indikator, die Blase rückt um ihre Höhe plus 10 pt nach unten (gemessen per `onGeometryChange`, gleiche Feder); angetippt 14 pt unter der Leiste |
| Pill | 26 pt hoch, Glas wie die Blase, Punkt 7 pt in der Farbe des Zustands, Zeichen des Agenten (SF Symbol, pi als „π“), Name 12 pt, höchstens 18 Zeichen |
| Zustände | wartet: Bernstein-Rand 1,5 pt und Schein, Name halbfett; arbeitet: Akzent; fertig: ganze Pill 55 %; bereit: gedämpft; unbekannt: Ring |
| Reihen | zentriert, höchstens 540 pt breit (breiter als die Blase, damit drei lange Namen in eine Reihe passen), 6 pt Abstand; höchstens sechs Pills, dann „+N“ |
| Klick | das Panel nimmt Klicks nur über den Rahmen der Pills an (wie bei „Stopp“, Abfrage alle 50 ms); Klick verwirft eine laufende Aufnahme und springt: herdr `pane.focus`, dann die erste normale App in der Eltern-Kette (`SessionJump`) |
| Vorführung | nach dem Schritt „Agenten“ einmal 8 s mit Hinweis „Halte ⌥ rechts, …“ unter den Pills (auch ohne Sitzungen) |

Bilder: `island-pills-1|3|8|tap|hint-<hell|dunkel>.png` per `--render-shots`.

## Änderungen am Datenfluss

1. Pegel aus `IslandMode` herausnehmen. Heute läuft jeder Pegelwert durch den Reducer und erzeugt einen neuen Zustand; mit umbrechendem Text würde das 12- bis 47-mal je Sekunde das Textlayout anstoßen. Der Pegel gehört in eine eigene beobachtbare Box, die nur der Canvas liest.
2. Mitgeschriebenes als zwei Teile (fest, unsicher). `TranscriptAccumulator` kennt beide schon, weitergegeben wird heute nur ein Text.
3. `IslandMode.confirm(question:)` trägt heute eine zusammengesetzte Zeichenkette (`IslandConfirmer.question(for:reason:)`). Nötig sind die Frage des Nutzers und die Teile einzeln: Zusammenfassung, Werkzeug, Grund, Argumente als Paare.
4. Beim Zuhören mit offener Rückfrage braucht die Ansicht die Rückfrage (der Reducer hält sie, die Ansicht bekommt sie nicht).
5. Vorläufiger Antworttext mit Umbruch: `IslandMode.working(user:status:text:)` reicht. Ollama strömt Wort für Wort, Cloud-Modelle liefern ein Stück (die Blase federt dann einmal auf die volle Größe). Der Text eines Schritts ist vorläufig: Folgt ein Werkzeugaufruf oder greift der Schutz gegen erfundene Aktionen, leert der Reducer ihn, und die Blase fällt auf die Statuszeile zurück. Das ist im Entwurf zu sehen („Arbeitet, Zwischentext") und der unruhigste Moment des Ganzen. Falls es stört: vorläufigen Text auf drei Zeilen begrenzen oder gedämpft zeigen, bis `.finished` kommt.
6. Kommen Textstücke schneller als etwa 30-mal je Sekunde, vor der Ansicht zusammenfassen.
7. Vorschau eines Screenshots: `ScreenCapturer` verkleinert gleich bei der Aufnahme (JPEG, höchstens 400 px), `AgentEvent.screenshot(preview:)` kommt nach `toolFinished`, der Reducer hält sie als `IslandState.preview` neben dem Modus (kein eigener Zustand); sie endet nach 1,8 s (`previewEnded`) oder mit jeder Änderung des Modus. Auf dem nächsten Screenshot ist sie nie, weil die Aufnahme alle Fenster des eigenen Prozesses herausfiltert.

## Zwischentext für den Endpunkt

Heute liefert `EndpointTranscriber` bis zum Loslassen keinen Text. Vorschlag: denselben Endpunkt während des Sprechens wiederholt mit dem wachsenden Puffer fragen.

- Takt: alle 0,8 s, frühestens 0,7 s nach der letzten Antwort, nur wenn mindestens 0,4 s neuer Ton dazugekommen ist, der nicht still ist (`isSilent`), und erst ab 1 s Aufnahme (auf sehr kurzen Stücken erfinden solche Modelle gern Text). Nie zwei Anfragen zugleich; ist eine unterwegs, fällt der Takt aus.
- Anzeige nach „LocalAgreement": Ein Wort gilt als fest, wenn zwei Durchläufe hintereinander es an derselben Stelle liefern (Vergleich ohne Groß/klein und Satzzeichen). Gezeigt wird immer der neueste Durchlauf, der feste Anfang normal, der Rest gedämpft. Im Entwurf ist das die Einstellung „Endpunkt, alle 0,8 s".
- Loslassen: laufende Zwischenanfrage abbrechen, dann wie heute den ganzen Puffer einmal senden. Nur dieses Ergebnis geht an das Modell.
- Eigene Wörter (`WordList`) auch auf den Zwischentext, wie heute schon bei Apple.
- Fehler einer Zwischenanfrage werden verworfen und nicht angezeigt. Im Protokoll keine Zeile je Zwischenanfrage, höchstens Anzahl und Summe in der einen `stt`-Zeile.
- Kosten: 16 kHz mono sind 32 KB je Sekunde. Weil jedes Mal der ganze Puffer geht, wächst die Summe quadratisch: 10 s Sprechen sind rund 12 Anfragen mit zusammen etwa 2 MB. Darum nach 20 s nur noch die letzten 15 s senden und den festen Anfang behalten, und den Takt strecken oder abschalten, wenn eine Antwort länger als der Takt braucht.
- Schalter: `voice.stt.interim`, an nur für Hosts im eigenen Netz (`VoiceEndpoint.isLocalNetwork`). Bei einem bezahlten Dienst kostete es ein Vielfaches je Aufnahme.

Alternativen: Apples Erkennung nur für die Anzeige mitlaufen lassen (echtes Strömen, lokal, aber zwei Erkenner, deren Texte sich unterscheiden können) oder ein strömendes Protokoll des Servers (kein Standard, bindet an einen Server).

## Leistung und Energie

- In Ruhe wird nichts gezeichnet, bei Antwort, Fehler und Wache nach dem Einschwingen auch nicht.
- Gezeichnet wird nur eine Fläche von 260 × 140 pt mit Pfaden und Verläufen. Gemessen habe ich nichts; im Browser lief es ohne Auffälligkeit, das sagt über SwiftUI wenig.
- `TimelineView(.animation)` läuft ohne `minimumInterval` mit der Bildrate des Bildschirms, auf ProMotion also 120-mal je Sekunde. Immer begrenzen.
- Die teuersten Stellen sind nicht der Canvas, sondern Textlayout beim Strömen (viermal je Änderung mit `ViewThatFits`) und der Schatten der Blase während einer Feder.

## Im Browser leicht, in Swift anders

| Im Entwurf | In Swift |
|---|---|
| `backdrop-filter` mit freiem Radius und Sättigung | `.ultraThinMaterial` mit Tönung; nicht einstellbar, sieht etwas anders aus |
| Blase so breit wie ihr Inhalt (`max-content`) | Größe messen und als Rahmen setzen, siehe Textblase |
| Mehrzeiliger Text, der am Anfang abgeschnitten wird | unten ausgerichtet beschneiden und maskieren, kein `truncationMode` |
| Schrift in Stufen per JavaScript-Schleife | `ViewThatFits` oder eigene Messfunktion |
| Feder in JavaScript über CSS-Variablen | SwiftUI-Feder mit denselben Werten; für den Radius des Indikators `Animatable` |
| Additives Mischen im Canvas | `blendMode = .plusLighter` im `drawLayer`; wirkt nur innerhalb der Zeichnung, nie auf den Schreibtisch |
| Kürzen langer Argumentwerte am Ende | in der Mitte kürzen (besser als im Entwurf) |
| Klickbarer „Stopp" | Rahmen melden und Zeiger abfragen wie heute |

## Nicht geprüft

- Kein Swift geschrieben oder gebaut; `make test` und `make shots` liefen nicht.
- Ob `ViewThatFits` beim Strömen ruhig bleibt und ob Text in einem animierten Rahmen wirklich nicht neu umbricht.
- Ob `installTap` eine kleinere Puffergröße einhält.
- Ob radiale Verläufe in `GraphicsContext` mit der Transformation gestaucht werden (Meeresleuchten) und ob ein Winkelverlauf als Strichfarbe so aussieht wie im Browser (Lichtkranz).
- `glassEffect` und Material im nicht aktivierenden Panel über Vollbild-Apps.
- Latenz des Endpunkts bei längeren Puffern; die 0,04 s gelten für kurze Aufnahmen.
- Der Entwurf lief nur in Chromium, nicht in Safari; das echte Mikrofon nur mit einem künstlichen Testgerät des Browsers.
- Wo das Echolot-Zeichen außerhalb der Insel noch vorkommt (22 pt, 16 × 12 pt in `Echolot.swift`) und ob es mitziehen soll.
- README-Bilder der Insel (`make readme-shots`) müssen nach dem Umbau neu erzeugt werden.
