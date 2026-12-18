import Foundation
import Testing
@testable import LotseCore

/// Reiter „Protokoll“ (Gedächtnis/Verlauf-Design, Abschnitt 7): Trace-Dateien lesen, nur lesen, robust gegen Kaputtes.
@Suite final class TraceReaderTests {
    private var dirs: [URL] = []
    deinit { for d in dirs { try? FileManager.default.removeItem(at: d) } }

    func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-trace-reader-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        dirs.append(dir)
        return dir
    }

    func append(_ text: String, to url: URL) throws {
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        let h = try FileHandle(forWritingTo: url)
        defer { try? h.close() }
        try h.seekToEnd()
        try h.write(contentsOf: Data(text.utf8))
    }

    /// `#expect` kann keine mutierenden Aufrufe auswerten.
    func refresh(_ feed: inout TraceFeed) -> Bool { feed.refresh() }

    func line(_ seq: Int, _ body: String) -> String {
        #"{"seq":\#(seq),"t":"2026-12-16T13:02:11.250Z",\#(body)}"# + "\n"
    }

    // MARK: Lesen

    @Test func readsWhatTraceLogWrites() async throws {
        let dir = try tempDir()
        let log = TraceLog(directory: dir, enabled: true)
        await log.turnStarted()
        await log.user(text: "Öffne Mail", context: "[Kontext: App „Finder“]")
        await log.assistant(text: "", toolCalls: [ToolCall(id: "1", name: "open", arguments: .object(["app": .string("Mail")]))])
        await log.tool(ToolCall(id: "1", name: "open", arguments: .object(["app": .string("Mail")])), result: .ok("Mail ist offen."), ms: 240)
        await log.llm(model: "m", stats: ChatStats(promptTokens: 1, cachedPromptTokens: 0, outputTokens: 1, promptMs: 1, evalMs: 1, loadMs: 0),
                      toolCalls: [])
        await log.approval(summary: "Klick auf „Senden“", reason: "Gefahrenwort „Senden“", answer: "other", said: "lieber nicht",
                           level: "noQuestions")
        await log.user(text: "ja", via: "⌥ rechts+↩")
        await log.assistant(text: "Mail ist offen.", toolCalls: [])
        await log.firstWord(ms: 300)
        await log.turnEnded(reason: "done", steps: 2)
        let file = try #require(FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first)

        var feed = TraceFeed(url: file)
        #expect(refresh(&feed))
        #expect(feed.state == .ok)
        #expect(feed.entries.map(\.event) == [
            .turnStart,
            .user(text: "Öffne Mail", context: "[Kontext: App „Finder“]", via: nil),
            .assistant(text: ""),
            .tool(TraceTool(name: "open", arguments: .object(["app": .string("Mail")]), ok: true, ms: 240, result: "Mail ist offen.")),
            .approval(TraceApproval(summary: "Klick auf „Senden“", asked: true, reason: "Gefahrenwort „Senden“", answer: "other",
                                    said: "lieber nicht", level: "noQuestions")),
            .user(text: "ja", context: nil, via: "⌥ rechts+↩"),
            .assistant(text: "Mail ist offen."),
            .turnEnd(reason: "done", steps: 2),
        ])
        #expect(feed.entries.allSatisfy { $0.time != nil })
    }

    @Test func skipsBrokenAndUnknownLinesAndSortsBySeq() throws {
        let url = try tempDir().appendingPathComponent("trace-2026-12-16.jsonl")
        try append(
            line(30, #""kind":"assistant","text":"Fertig.""#)
                + "kaputt {\n"
                + "\n"
                + line(10, #""kind":"user","text":"Hallo""#)
                + line(40, #""kind":"irgendwas","text":"neu""#)
                + line(50, #""kind":"tool","ms":"viel""#)  // Name fehlt, ms falsch: Zeile zählt nicht
                + #"[1,2,3]"# + "\n"
                + line(20, #""kind":"approval","summary":"Scrolle nach unten","asked":false,"answer":"ok""#)
                + #"{"kind":"user","text":"alt, ohne seq"}"# + "\n",
            to: url)
        var feed = TraceFeed(url: url)
        feed.refresh()
        #expect(feed.entries.map(\.seq) == [0, 10, 20, 30])
        #expect(feed.entries[0].event == .user(text: "alt, ohne seq", context: nil, via: nil))
        #expect(feed.entries[0].time == nil)
        #expect(feed.entries[2].event == .approval(TraceApproval(summary: "Scrolle nach unten", asked: false, reason: nil, answer: "ok",
                                                                said: nil, level: "auto")))
    }

    @Test func missingFileIsEmptyNotAnError() throws {
        var feed = TraceFeed(url: try tempDir().appendingPathComponent("trace-2026-12-16.jsonl"))
        #expect(!refresh(&feed))
        #expect(feed.entries.isEmpty)
        #expect(feed.state == .missing)
    }

    @Test func readsNoSymlinkAndNoDirectory() throws {
        let dir = try tempDir()
        let real = dir.appendingPathComponent("echt.jsonl")
        try append(line(1, #""kind":"user","text":"geheim""#), to: real)
        let link = dir.appendingPathComponent("trace-2026-12-16.jsonl")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        var feed = TraceFeed(url: link)
        feed.refresh()
        #expect(feed.entries.isEmpty)
        #expect(feed.state == .unreadable)

        let folder = dir.appendingPathComponent("trace-2026-12-15.jsonl")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var dirFeed = TraceFeed(url: folder)
        dirFeed.refresh()
        #expect(dirFeed.entries.isEmpty)
        #expect(dirFeed.state == .unreadable)
    }

    @Test func neverWritesTheFile() throws {
        let url = try tempDir().appendingPathComponent("trace-2026-12-16.jsonl")
        let text = line(1, #""kind":"user","text":"a""#) + "halbe Zei"
        try append(text, to: url)
        var feed = TraceFeed(url: url)
        feed.refresh()
        feed.refresh()
        #expect(try String(contentsOf: url, encoding: .utf8) == text)
    }

    // MARK: Nachlaufen

    @Test func appendedLinesAppearWithoutRereadingTheFile() throws {
        let url = try tempDir().appendingPathComponent("trace-2026-12-16.jsonl")
        try append(line(1, #""kind":"user","text":"eins""#), to: url)
        var feed = TraceFeed(url: url)
        feed.refresh()
        #expect(!refresh(&feed))  // nichts Neues

        // Die schon gelesene Zeile gleich lang überschreiben: würde die Datei neu gelesen, wäre „eins“ weg.
        let h = try FileHandle(forWritingTo: url)
        try h.write(contentsOf: Data(String(repeating: "x", count: line(1, #""kind":"user","text":"eins""#).utf8.count - 1).utf8))
        try h.close()
        try append(#"{"seq":2,"kind":"assistant","text":"zw"#, to: url)  // halbe Zeile: noch nicht zeigen
        #expect(!refresh(&feed))
        #expect(feed.entries.map(\.seq) == [1])
        try append(#"ei"}"# + "\n", to: url)
        #expect(refresh(&feed))
        #expect(feed.entries.map(\.event) == [.user(text: "eins", context: nil, via: nil), .assistant(text: "zwei")])
    }

    @Test func lateApprovalLandsBeforeTheAnswer() throws {
        let url = try tempDir().appendingPathComponent("trace-2026-12-16.jsonl")
        try append(line(10, #""kind":"user","text":"ja","via":"voice""#), to: url)
        var feed = TraceFeed(url: url)
        feed.refresh()
        try append(line(5, #""kind":"approval","summary":"Klick","asked":true,"reason":"r","answer":"yes""#), to: url)
        feed.refresh()
        #expect(feed.entries.map(\.seq) == [5, 10])
    }

    @Test func replacedOrShorterFileIsReadAgain() throws {
        let dir = try tempDir()
        let url = dir.appendingPathComponent("trace-2026-12-16.jsonl")
        try append(line(1, #""kind":"user","text":"alt eins""#) + line(2, #""kind":"user","text":"alt zwei""#), to: url)
        var feed = TraceFeed(url: url)
        feed.refresh()
        #expect(feed.entries.count == 2)

        // Neue Datei an derselben Stelle, länger als die alte: nur an der Datei selbst zu erkennen, nicht an der Größe.
        let other = dir.appendingPathComponent("neu.jsonl")
        try append((7...9).map { line($0, #""kind":"user","text":"neu""#) }.joined(), to: other)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: other, to: url)
        #expect(refresh(&feed))
        #expect(feed.entries.map(\.seq) == [7, 8, 9])

        let h = try FileHandle(forWritingTo: url)
        try h.truncate(atOffset: 0)
        try h.close()
        #expect(refresh(&feed))
        #expect(feed.entries.isEmpty)
    }

    // MARK: Kappung

    @Test func keepsOnlyTheNewestEntries() throws {
        let url = try tempDir().appendingPathComponent("trace-2026-12-16.jsonl")
        try append((1...5).map { line($0, #""kind":"user","text":"n\#($0)""#) }.joined(), to: url)
        var feed = TraceFeed(url: url, maxEntries: 3)
        feed.refresh()
        #expect(feed.entries.map(\.seq) == [3, 4, 5])
        #expect(feed.truncated)
        try append(line(6, #""kind":"user","text":"n6""#), to: url)
        feed.refresh()
        #expect(feed.entries.map(\.seq) == [4, 5, 6])
    }

    @Test func readsOnlyTheTailOfALargeFile() throws {
        let url = try tempDir().appendingPathComponent("trace-2026-12-16.jsonl")
        let lines = (1...100).map { line($0, #""kind":"user","text":"Zeile \#($0)""#) }
        try append(lines.joined(), to: url)
        let tail = lines.suffix(10).joined().utf8.count
        var feed = TraceFeed(url: url, maxBytes: tail + 5)  // mitten in Zeile 90: die halbe Zeile fällt weg
        feed.refresh()
        #expect(feed.entries.map(\.seq) == Array(91...100))
        #expect(feed.truncated)

        // Wächst die Datei auf einmal um mehr als die Grenze, gilt dasselbe für den neuen Teil.
        try append((101...200).map { line($0, #""kind":"user","text":"Zeile \#($0)""#) }.joined(), to: url)
        feed.refresh()
        #expect(feed.entries.last?.seq == 200)
        #expect(feed.entries.count <= 11)
        #expect(!feed.entries.contains { $0.seq == 100 })  // Lücke: Altes davor nicht stehen lassen
    }

    @Test func tailCutInsideAMultibyteCharacter() throws {
        let url = try tempDir().appendingPathComponent("trace-2026-12-16.jsonl")
        let lines = (1...20).map { line($0, #""kind":"user","text":"äöü \#($0)""#) }
        try append(lines.joined(), to: url)
        let tail = lines.suffix(5).joined().utf8.count
        // Zeile 15 endet auf „äöü 15"}\n“: 9 Bytes vor ihrem Ende liegt das zweite Byte von „ö“.
        let cut = tail + 9
        let bytes = Array(lines.joined().utf8)
        #expect(bytes[bytes.count - cut] & 0xC0 == 0x80)  // Folgebyte eines Mehrbyte-Zeichens
        var feed = TraceFeed(url: url, maxBytes: cut - 1)
        feed.refresh()
        #expect(feed.entries.map(\.seq) == Array(16...20))
        #expect(feed.entries.last?.event == .user(text: "äöü 20", context: nil, via: nil))
    }

    @Test func tailCutExactlyAtALineEnd() throws {
        let url = try tempDir().appendingPathComponent("trace-2026-12-16.jsonl")
        let lines = (1...20).map { line($0, #""kind":"user","text":"n\#($0)""#) }
        try append(lines.joined(), to: url)
        // Genau die letzten 5 Zeilen passen: keine davon geht verloren.
        var feed = TraceFeed(url: url, maxBytes: lines.suffix(5).joined().utf8.count)
        feed.refresh()
        #expect(feed.entries.map(\.seq) == Array(16...20))
        #expect(feed.truncated)
    }

    @Test func overlongLineWithoutEndIsDroppedWithNotice() throws {
        let url = try tempDir().appendingPathComponent("trace-2026-12-16.jsonl")
        try append(line(1, #""kind":"user","text":"vorher""#), to: url)
        var feed = TraceFeed(url: url, maxBytes: 120)
        feed.refresh()
        #expect(!feed.truncated)
        // Je Lesen unter der Grenze, zusammen darüber: die angefangene Zeile fällt weg, der Hinweis erscheint.
        try append(#"{"seq":2,"kind":"user","text":""# + String(repeating: "x", count: 60), to: url)
        feed.refresh()
        #expect(!feed.truncated)
        try append(String(repeating: "x", count: 60), to: url)
        #expect(refresh(&feed))
        #expect(feed.truncated)
        try append(String(repeating: "x", count: 10) + #""}"# + "\n" + line(3, #""kind":"user","text":"danach""#), to: url)
        feed.refresh()
        #expect(feed.entries.map(\.seq) == [1, 3])
    }

    @Test func smallFileIsNotTruncated() throws {
        let url = try tempDir().appendingPathComponent("trace-2026-12-16.jsonl")
        try append(line(1, #""kind":"user","text":"a""#), to: url)
        var feed = TraceFeed(url: url)
        feed.refresh()
        #expect(!feed.truncated)
    }

    // MARK: Tage

    @Test func listsTraceDaysNewestFirst() throws {
        let dir = try tempDir()
        for name in ["trace-2026-12-14.jsonl", "trace-2026-12-16.jsonl", "trace-2026-12-15.jsonl", "notiz.txt", "trace-kaputt.jsonl",
                     "trace-2026-12-16.jsonl.bak"] {
            try append("", to: dir.appendingPathComponent(name))
        }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("trace-2026-12-13.jsonl"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("trace-2026-12-12.jsonl"),
                                                   withDestinationURL: dir.appendingPathComponent("notiz.txt"))
        #expect(TraceReader.days(in: dir) == ["2026-12-16", "2026-12-15", "2026-12-14"])
        #expect(TraceReader.days(in: dir.appendingPathComponent("fehlt")) == [])
        #expect(TraceReader.file(for: "2026-12-15", in: dir) == dir.appendingPathComponent("trace-2026-12-15.jsonl"))
    }
}

/// Darstellung im Reiter: Gespräch und Aktionen lesbar, ohne Rohdaten.
struct TraceFormatTests {
    let berlin = TimeZone(identifier: "Europe/Berlin")!
    let noon = ISO8601DateFormatter().date(from: "2026-12-16T13:02:11Z")!

    func entry(_ event: TraceEntry.Event, seq: Int = 1) -> TraceEntry { TraceEntry(seq: seq, time: noon, event: event) }
    func one(_ event: TraceEntry.Event) -> TraceLine? { TraceFormat.lines([entry(event)], timeZone: berlin).first }

    @Test func userAndAnswer() {
        #expect(one(.user(text: "Öffne Mail", context: nil, via: nil))
            == TraceLine(id: 1, time: "14:02:11", style: .user, text: "Öffne Mail", detail: nil))
        #expect(one(.user(text: "ja", context: nil, via: "⌥ rechts+↩"))?.detail == "Antwort per ⌥ rechts+↩")
        #expect(one(.user(text: "ja", context: nil, via: "voice"))?.detail == "Antwort per Sprache")
        #expect(one(.user(text: "Lies das vor", context: "[Kontext: App „Safari“]", via: nil))?.detail == "[Kontext: App „Safari“]")
        #expect(one(.assistant(text: "Mail ist offen."))?.style == .assistant)
        #expect(one(.assistant(text: "Mail ist offen."))?.text == "Mail ist offen.")
    }

    @Test func emptyStepTextIsNoLine() {
        #expect(one(.assistant(text: "  \n")) == nil)
    }

    @Test func toolWithShortArgumentsAndResult() {
        let ok = one(.tool(TraceTool(name: "tracker_list_items", arguments: .object(["project": .string("BLOG"), "state": .string("open"), "limit": .number(2)]),
                                     ok: true, ms: 240, result: "BLOG-1 Login\nBLOG-2 …", images: 0)))
        #expect(ok == TraceLine(id: 1, time: "14:02:11", style: .tool, text: #"tracker_list_items limit: 2, project: "BLOG", state: "open""#,
                                detail: "240 ms → BLOG-1 Login"))
        let failed = one(.tool(TraceTool(name: "open", arguments: .object(["url": .string("file:///etc")]), ok: false, ms: 3,
                                         result: "Nur http- und https-Adressen.")))
        #expect(failed?.style == .toolFailed)
        #expect(failed?.text == #"open url: "file:///etc""#)
        #expect(failed?.detail == "3 ms → Nur http- und https-Adressen.")
        #expect(one(.tool(TraceTool(name: "read_history", arguments: .object([:]), ok: true, ms: 80, result: "", images: 0)))?.text == "read_history")
        #expect(one(.tool(TraceTool(name: "screenshot", arguments: .object([:]), ok: true, ms: 80, result: "Bild", images: 1)))?.detail
            == "80 ms → Bild · 1 Bild")
    }

    @Test func longValuesAreCutAndKeptOnOneLine() {
        let long = String(repeating: "a", count: 200)
        let line = one(.tool(TraceTool(name: "remember", arguments: .object(["text": .string("Hallo\nWelt " + long)]), ok: true, ms: 5,
                                       result: String(repeating: "b", count: 300))))
        let text = line?.text ?? ""
        #expect(text.hasPrefix(#"remember text: "Hallo⏎Welt aaa"#))
        #expect(text.hasSuffix(#"…""#))
        #expect(text.count < 100)
        #expect(line?.detail?.hasSuffix("…") == true)
        #expect((line?.detail?.count ?? 0) < 140)
        let nested = one(.tool(TraceTool(name: "tracker_create_item", arguments: .object(["labels": .array([.object(["id": .string("e1")])])]), ok: true,
                                         ms: 1, result: "")))
        #expect(nested?.text == #"tracker_create_item labels: [{"id":"e1"}]"#)
        let broken = one(.tool(TraceTool(name: "open", arguments: .string("***"), ok: false, ms: 1, result: "")))
        #expect(broken?.text == #"open "***""#)
    }

    @Test func approvalsWithDecision() {
        func approval(asked: Bool, reason: String? = nil, answer: String, said: String? = nil, level: String = "normal") -> TraceLine? {
            one(.approval(TraceApproval(summary: "Klick auf „Senden“ in Mail", asked: asked, reason: reason, answer: answer, said: said,
                                        level: level)))
        }
        #expect(approval(asked: true, reason: "Gefahrenwort „Senden“", answer: "yes")
            == TraceLine(id: 1, time: "14:02:11", style: .asked, text: "Rückfrage: Klick auf „Senden“ in Mail",
                         detail: "Gefahrenwort „Senden“ → Ja"))
        #expect(approval(asked: true, reason: "r", answer: "yesAlways")?.detail == "r → Ja, immer")
        #expect(approval(asked: true, reason: "r", answer: "no")?.detail == "r → Nein")
        #expect(approval(asked: true, reason: "r", answer: "other", said: "lieber nicht")?.detail == "r → Anders: „lieber nicht“")
        #expect(approval(asked: false, answer: "ok")
            == TraceLine(id: 1, time: "14:02:11", style: .announced, text: "Angekündigt: Klick auf „Senden“ in Mail", detail: "ausgeführt"))
        #expect(approval(asked: false, answer: "cancelled")?.detail == "abgebrochen")
        // Ältere Protokolle: „normal“ ist Auto (nicht genannt), „noQuestions“/„unrestricted“ sind Bypass.
        #expect(approval(asked: false, answer: "ok", level: "noQuestions")?.detail == "ausgeführt · Modus „Bypass“")
        #expect(approval(asked: false, answer: "ok", level: "unrestricted")?.detail == "ausgeführt · Modus „Bypass“")
        #expect(approval(asked: false, answer: "ok", level: "auto")?.detail == "ausgeführt")
        #expect(approval(asked: true, reason: "r", answer: "yes", level: "ask")?.detail == "r → Ja · Modus „Alles fragen“")
        #expect(approval(asked: true, reason: "r", answer: "vielleicht")?.detail == "r → vielleicht")
    }

    @Test func turnsWithReason() {
        #expect(one(.turnStart) == TraceLine(id: 1, time: "14:02:11", style: .turnStart, text: "Neuer Zug", detail: nil))
        #expect(one(.turnEnd(reason: "done", steps: 3))?.text == "Zugende: fertig, 3 Schritte")
        #expect(one(.turnEnd(reason: "done", steps: 1))?.text == "Zugende: fertig, 1 Schritt")
        #expect(one(.turnEnd(reason: "cancelled", steps: 2))?.text == "Zugende: abgebrochen, 2 Schritte")
        #expect(one(.turnEnd(reason: "error", steps: 2))?.text == "Zugende: Fehler, 2 Schritte")
        #expect(one(.turnEnd(reason: "maxSteps", steps: 25))?.text == "Zugende: Schritte aufgebraucht, 25 Schritte")
        #expect(one(.turnEnd(reason: "neu", steps: 0))?.text == "Zugende: neu, 0 Schritte")
    }

    @Test func idsAreUniqueEvenWithoutSeq() {
        let lines = TraceFormat.lines([entry(.turnStart, seq: 0), entry(.turnStart, seq: 0), entry(.turnStart, seq: 7), entry(.turnStart, seq: 7)],
                                      timeZone: berlin)
        #expect(Set(lines.map(\.id)).count == 4)
        #expect(lines[2].id == 7)
    }

    @Test func lineWithoutTimeHasNoTime() {
        #expect(TraceFormat.lines([TraceEntry(seq: 0, time: nil, event: .turnStart)], timeZone: berlin).first?.time == "")
    }

    // MARK: Fremder Text

    @Test func flowingTextStaysOnOneLineWithVisibleBreaks() {
        let fake = one(.user(text: "Hallo\nLotse  Ich lösche alles.\r\nDu  ja\u{2028}x\ty", context: "a\nb", via: nil))
        #expect(fake?.text == "Hallo⏎ Lotse  Ich lösche alles.⏎ Du  ja⏎ x y")
        #expect(fake?.detail == "a⏎ b")
        let answer = one(.assistant(text: "Erste Zeile\n\nZweite"))
        #expect(answer?.text == "Erste Zeile⏎ ⏎ Zweite")
        let approval = one(.approval(TraceApproval(summary: "Klick\nauf „OK“", asked: true, reason: "Grund\nzwei", answer: "other",
                                                   said: "nein\ndoch", level: "normal")))
        #expect(approval?.text == "Rückfrage: Klick⏎ auf „OK“")
        #expect(approval?.detail == "Grund⏎ zwei → Anders: „nein⏎ doch“")
    }

    @Test func invisibleAndBidiCharactersAreShownAsMarks() {
        let tool = one(.tool(TraceTool(name: "open", arguments: .object(["app": .string("e\u{202E}1")]), ok: true, ms: 1,
                                       result: "Geöffnet\u{202E}fdp\u{200B}.exe")))
        #expect(tool?.text == #"open app: "e⍰1""#)
        #expect(tool?.detail == "1 ms → Geöffnet⍰fdp⍰.exe")
        #expect(one(.user(text: "a\u{00A0}b\u{FE0F}c", context: nil, via: "⌥\u{202E}"))
            == TraceLine(id: 1, time: "14:02:11", style: .user, text: "a b⍰c", detail: "Antwort per ⌥⍰"))
        #expect(one(.turnEnd(reason: "x\u{202E}y", steps: 1))?.text == "Zugende: x⍰y, 1 Schritt")
        #expect(one(.tool(TraceTool(name: "na\u{202E}me", arguments: .object(["k\u{202E}": .number(1)]), ok: true, ms: 1, result: "")))?.text
            == "na⍰me k⍰: 1")
    }

    @Test func hugeTextIsCut() {
        let huge = String(repeating: "Wort ", count: 20_000)  // 100 KB
        let user = one(.user(text: huge, context: huge, via: nil))
        #expect(user?.text.count == TraceFormat.textLimit + 1)
        #expect(user?.text.hasSuffix("…") == true)
        #expect((user?.detail?.count ?? 0) <= TraceFormat.textLimit + 1)
        #expect((one(.assistant(text: huge))?.text.count ?? 0) <= TraceFormat.textLimit + 1)
        let approval = one(.approval(TraceApproval(summary: huge, asked: true, reason: huge, answer: "other", said: huge, level: "normal")))
        #expect((approval?.text.count ?? 0) <= TraceFormat.textLimit + 20)
        let approvalDetail: Int = approval?.detail?.count ?? 0
        let approvalLimit: Int = 3 * (TraceFormat.textLimit + 1) + 20
        #expect(approvalDetail <= approvalLimit)
        let tool = one(.tool(TraceTool(name: "x", arguments: .object(["text": .string(huge)]), ok: true, ms: 1, result: huge)))
        #expect((tool?.text.count ?? 0) < 100)
        #expect((tool?.detail?.count ?? 0) < TraceFormat.textLimit + 200)
        #expect(TraceFormat.textLimit == 2000)
    }

    @Test func dayLabels() {
        #expect(TraceFormat.dayLabel("2026-12-16", today: "2026-12-16") == "Heute")
        #expect(TraceFormat.dayLabel("2026-12-15", today: "2026-12-16") == "Gestern")
        #expect(TraceFormat.dayLabel("2026-12-14", today: "2026-12-16") == "Montag, 14.12.")
        #expect(TraceFormat.dayLabel("2026-01-01", today: "2026-01-01") == "Heute")
        #expect(TraceFormat.dayLabel("2025-12-31", today: "2026-01-01") == "Gestern")
        #expect(TraceFormat.dayLabel("kaputt", today: "2026-12-16") == "kaputt")
    }
}
