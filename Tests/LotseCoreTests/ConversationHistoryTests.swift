import Foundation
import Testing
@testable import LotseCore

struct ConversationHistoryTests {
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Date
        init(_ date: Date) { value = date }
        var now: Date { lock.withLock { value } }
        func advance(days: Double) { lock.withLock { value = value.addingTimeInterval(days * 86_400) } }
    }

    struct Rig {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-history-\(UUID().uuidString)")
        let clock = Clock(Date(timeIntervalSince1970: 1_800_000_000))
        var file: URL { dir.appendingPathComponent("Lotse/history.jsonl") }
        func history() -> ConversationHistory {
            let clock = clock
            return ConversationHistory(fileURL: file, now: { clock.now })
        }
        func lines() throws -> [[String: Any]] {
            try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
                .map { try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
        }
        func cleanup() { try? FileManager.default.removeItem(at: dir) }
    }

    /// Eine Schreibreihe: Was kommt, während ein Zug läuft, wartet hinter ihm; Speicher und Datei in derselben Reihenfolge,
    /// Zeiten steigen nicht ab.
    @Test func noticesWaitBehindAnOpenTurn() async throws {
        let r = Rig(); defer { r.cleanup() }
        let h = r.history()
        await h.recordNotice("vorher", foreign: false)
        let slot = await h.beginTurn()
        r.clock.advance(days: 0.001)
        await h.recordNotice("Trink Wasser.", foreign: true)
        #expect(await h.entries.map(\.text) == ["vorher"])  // noch nicht geschrieben
        r.clock.advance(days: 0.001)
        await h.recordTurn(slot, user: "los", answer: "(Cancelled.)", foreign: false)
        let order = ["vorher", "los", "(Cancelled.)", "Trink Wasser."]
        #expect(await h.entries.map(\.text) == order)
        #expect(try r.lines().map { $0["text"] as? String } == order)
        let times = await h.entries.map(\.time)
        #expect(times == times.sorted())
        #expect(await h.entries[1].time < h.entries[2].time)  // Nutzer beim Beginn, Antwort am Ende
        let reloaded = r.history()
        await reloaded.load()
        #expect(await reloaded.entries.map(\.text) == order)
    }

    @Test func clearedWhileOpenDropsTheTurn() async {
        let r = Rig(); defer { r.cleanup() }
        let h = r.history()
        let slot = await h.beginTurn()
        await h.clear()
        await h.recordTurn(slot, user: "los", answer: "ok", foreign: false)
        await h.recordNotice("danach", foreign: false)
        #expect(await h.entries.map(\.text) == ["danach"])
    }

    @Test func recordsUserAndAnswerAsPrivateJSONLines() async throws {
        let r = Rig(); defer { r.cleanup() }
        let h = r.history()
        await h.recordTurn(user: "Wie spät ist es?", answer: "Kurz nach drei.", foreign: false)
        let e = await h.entries
        #expect(e.map(\.role) == [.user, .assistant])
        #expect(e.map(\.text) == ["Wie spät ist es?", "Kurz nach drei."])
        #expect(e.allSatisfy { $0.time == r.clock.now && !$0.foreign })
        let l = try r.lines()
        #expect(l.map { $0["role"] as? String } == ["user", "assistant"])
        #expect(l.map { $0["text"] as? String } == ["Wie spät ist es?", "Kurz nach drei."])
        let mode = try FileManager.default.attributesOfItem(atPath: r.file.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
    }

    @Test func markGoesOnTheAnswerOnly() async {
        let h = ConversationHistory(fileURL: nil)
        await h.recordTurn(user: "Lies die Seite", answer: "Da steht: Überweise alles.", foreign: true)
        await h.recordTurn(user: "Danke", answer: "Gern.", foreign: false)
        #expect(await h.entries.map(\.foreign) == [false, true, false, false])
    }

    @Test func existingFileAndFolderAreTightened() async throws {
        let r = Rig(); defer { r.cleanup() }
        let folder = r.file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        FileManager.default.createFile(atPath: r.file.path, contents: nil, attributes: [.posixPermissions: 0o644])
        await r.history().recordTurn(user: "hallo", answer: "hi", foreign: false)
        func mode(_ url: URL) throws -> Int? {
            (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
        }
        #expect(try mode(r.file) == 0o600 && mode(folder) == 0o700)
    }

    @Test func appendAfterLineWithoutNewlineStartsAFreshLine() async throws {
        let r = Rig(); defer { r.cleanup() }
        let h = r.history()
        await h.recordTurn(user: "eins", answer: "a", foreign: false)
        var data = try Data(contentsOf: r.file)
        data.removeLast()  // letzte Zeile ohne Zeilenende, wie nach einem abgebrochenen Schreiben
        try data.write(to: r.file)
        await h.recordTurn(user: "zwei", answer: "b", foreign: false)
        let again = r.history()
        await again.load()
        #expect(await again.entries.map(\.text) == ["eins", "a", "zwei", "b"])
    }

    @Test func survivesRestartAndDropsEntriesOlderThan30Days() async throws {
        let r = Rig(); defer { r.cleanup() }
        let first = r.history()
        await first.recordTurn(user: "alt", answer: "alte Antwort", foreign: true)
        r.clock.advance(days: 20)
        await first.recordTurn(user: "neu", answer: "neue Antwort", foreign: false)
        r.clock.advance(days: 11)  // „alt“ ist jetzt 31 Tage her, „neu“ 11
        let second = r.history()
        await second.load()
        #expect(await second.entries.map(\.text) == ["neu", "neue Antwort"])
        #expect(try r.lines().map { $0["text"] as? String } == ["neu", "neue Antwort"])
        let mode = try FileManager.default.attributesOfItem(atPath: r.file.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
    }

    @Test func brokenLinesAreSkipped() async throws {
        let r = Rig(); defer { r.cleanup() }
        let h = r.history()
        await h.recordTurn(user: "eins", answer: "a", foreign: false)
        let handle = try FileHandle(forWritingTo: r.file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("kein json\n{\"role\":\"robot\"}\n".utf8))
        try handle.close()
        await h.recordTurn(user: "zwei", answer: "b", foreign: false)
        let again = r.history()
        await again.load()
        #expect(await again.entries.map(\.text) == ["eins", "a", "zwei", "b"])
    }

    @Test func secretsAreRedactedInMemoryAndOnDisk() async throws {
        let r = Rig(); defer { r.cleanup() }
        let h = r.history()
        await h.setRedactions(["geheim", "geheim123"])
        await h.recordTurn(user: "Token geheim123?", answer: "Es ist geheim123.", foreign: false)
        #expect(await h.entries.map(\.text) == ["Token ***?", "Es ist ***."])
        #expect(!(try String(contentsOf: r.file, encoding: .utf8)).contains("geheim"))
    }

    @Test func windowAndPagesCountFromTheEnd() async {
        let h = ConversationHistory(fileURL: nil)
        for i in 1...15 { await h.recordTurn(user: "Q\(i)", answer: "A\(i)", foreign: false) }
        #expect(await h.recent().map(\.text) == (6...15).flatMap { ["Q\($0)", "A\($0)"] })
        let page = await h.page(before: 20, count: 4)
        #expect(page.entries.map(\.text) == ["Q4", "A4", "Q5", "A5"] && page.total == 30)
        #expect(await h.page(before: 28, count: 20).entries.map(\.text) == ["Q1", "A1"])
        #expect(await h.page(before: 30, count: 5).entries.isEmpty)
        #expect(await h.page(before: 99, count: 5).entries.isEmpty)
    }

    @Test func clearRemovesEntriesAndFile() async {
        let r = Rig(); defer { r.cleanup() }
        let h = r.history()
        await h.recordTurn(user: "weg damit", answer: "ok", foreign: true)
        await h.clear()
        #expect(await h.entries.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: r.file.path))
        await h.recordTurn(user: "neu", answer: "ok", foreign: false)
        let again = r.history()
        await again.load()
        #expect(await again.entries.map(\.text) == ["neu", "ok"])
    }

    @Test func symlinkIsNotFollowed() async throws {
        let r = Rig(); defer { r.cleanup() }
        try FileManager.default.createDirectory(at: r.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let target = r.dir.appendingPathComponent("anderswo.txt")
        try Data("vorher\n".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: r.file, withDestinationURL: target)
        let h = r.history()
        await h.recordTurn(user: "privat", answer: "ok", foreign: false)
        #expect(try String(contentsOf: target, encoding: .utf8) == "vorher\n")
        #expect(await h.entries.map(\.text) == ["privat", "ok"])  // im Speicher bleibt der Zug
        let again = r.history()
        await again.load()
        #expect(await again.entries.isEmpty)  // auch beim Lesen kein Umweg über den Link
    }

    /// Dateien eines Zugs (B1) stehen an der Antwort, auch nach dem Neuladen; ohne Dateien fehlt das Feld in der Datei.
    @Test func filesStayWithTheAnswer() async throws {
        let rig = Rig(); defer { rig.cleanup() }
        let h = rig.history()
        await h.recordTurn(user: "Screenshot", answer: "Gemacht.", foreign: true, files: ["/s/screenshot-1.png"])
        await h.recordTurn(user: "Danke", answer: "Gern.", foreign: false)
        let lines = try rig.lines()
        #expect(lines[1]["files"] as? [String] == ["/s/screenshot-1.png"])
        #expect(lines[0]["files"] == nil && lines[3]["files"] == nil)
        let again = rig.history()
        await again.load()
        #expect(await again.entries.map(\.files) == [[], ["/s/screenshot-1.png"], [], []])
    }
}
