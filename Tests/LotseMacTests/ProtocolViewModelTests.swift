import Foundation
import LotseCore
import Testing
@testable import LotseMac

/// Reiter „Protokoll“: Tag wählen, heute live nachlaufen, nur lesen.
@Suite final class ProtocolViewModelTests {
    private var dirs: [URL] = []
    deinit { for d in dirs { try? FileManager.default.removeItem(at: d) } }

    func tempDir(create: Bool = true) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-protocol-vm-\(UUID().uuidString)")
        if create { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        dirs.append(dir)
        return dir
    }

    func append(_ text: String, day: String, in dir: URL) throws {
        let url = dir.appendingPathComponent("trace-\(day).jsonl")
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        let h = try FileHandle(forWritingTo: url)
        defer { try? h.close() }
        try h.seekToEnd()
        try h.write(contentsOf: Data(text.utf8))
    }

    func user(_ seq: Int, _ text: String) -> String {
        #"{"seq":\#(seq),"t":"2026-12-16T13:02:11.250Z","kind":"user","text":"\#(text)"}"# + "\n"
    }

    final class Clock { var day = "2026-12-16" }

    @Test func todayIsSelectedAndListedEvenWithoutFile() async throws {
        let dir = try tempDir()
        try append(user(1, "gestern"), day: "2026-12-15", in: dir)
        let vm = ProtocolViewModel(directory: dir, today: { "2026-12-16" })
        await vm.refresh()
        #expect(vm.days == ["2026-12-16", "2026-12-15"])
        #expect(vm.selectedDay == "2026-12-16")
        #expect(vm.lines.isEmpty)
        #expect(vm.emptyText == "Heute noch keine Einträge.")
        #expect(vm.label(for: "2026-12-15") == "Gestern")
        #expect(vm.fileURL == nil)  // nichts im Finder zu zeigen außer dem Ordner
        #expect(vm.folderURL == dir)
        #expect(vm.canReveal)
    }

    @Test func showsTheSelectedDay() async throws {
        let dir = try tempDir()
        try append(user(1, "heute"), day: "2026-12-16", in: dir)
        try append(user(1, "vorgestern"), day: "2026-12-14", in: dir)
        let vm = ProtocolViewModel(directory: dir, today: { "2026-12-16" })
        await vm.refresh()
        #expect(vm.lines.map(\.text) == ["heute"])
        #expect(vm.fileURL == dir.appendingPathComponent("trace-2026-12-16.jsonl"))
        await vm.select("2026-12-14")
        #expect(vm.selectedDay == "2026-12-14")
        #expect(vm.lines.map(\.text) == ["vorgestern"])
        #expect(vm.emptyText == nil)
    }

    @Test func newLinesAppearOnRefresh() async throws {
        let dir = try tempDir()
        try append(user(1, "eins"), day: "2026-12-16", in: dir)
        let vm = ProtocolViewModel(directory: dir, today: { "2026-12-16" })
        await vm.refresh()
        try append(user(2, "zwei"), day: "2026-12-16", in: dir)
        await vm.refresh()
        #expect(vm.lines.map(\.text) == ["eins", "zwei"])
    }

    @Test func followsTodayAcrossMidnight() async throws {
        let dir = try tempDir()
        try append(user(1, "alt"), day: "2026-12-16", in: dir)
        let clock = Clock()
        let vm = ProtocolViewModel(directory: dir, today: { clock.day })
        await vm.refresh()
        clock.day = "2026-12-17"
        try append(user(2, "neu"), day: "2026-12-17", in: dir)
        await vm.refresh()
        #expect(vm.selectedDay == "2026-12-17")
        #expect(vm.lines.map(\.text) == ["neu"])

        // Ein älterer Tag bleibt gewählt.
        await vm.select("2026-12-16")
        clock.day = "2026-12-18"
        await vm.refresh()
        #expect(vm.selectedDay == "2026-12-16")
    }

    @Test func noticesForCapAndUnreadableFile() async throws {
        let dir = try tempDir()
        try append((1...5).map { user($0, "n\($0)") }.joined(), day: "2026-12-16", in: dir)
        let vm = ProtocolViewModel(directory: dir, today: { "2026-12-16" }, maxEntries: 3)
        await vm.refresh()
        #expect(vm.lines.map(\.text) == ["n3", "n4", "n5"])
        #expect(vm.notice == "Nur die neuesten 3 Einträge; Älteres steht in der Datei.")

        try FileManager.default.createDirectory(at: dir.appendingPathComponent("trace-2026-12-15.jsonl"), withIntermediateDirectories: true)
        await vm.select("2026-12-15")
        #expect(vm.emptyText == "Die Protokolldatei ist nicht lesbar.")
        #expect(vm.notice == nil)
    }

    @Test func onlyReads() async throws {
        let dir = try tempDir(create: false)
        let vm = ProtocolViewModel(directory: dir, today: { "2026-12-16" })
        await vm.refresh()
        #expect(!FileManager.default.fileExists(atPath: dir.path))
        #expect(vm.days == ["2026-12-16"])
        #expect(!vm.canReveal)  // weder Datei noch Ordner
    }
}
