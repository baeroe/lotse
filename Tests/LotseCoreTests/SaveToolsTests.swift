import CoreGraphics
import Foundation
import Testing
@testable import LotseCore

/// Speichert nichts, merkt sich die Aufrufe.
final class FakeSaver: ScreenshotSaving, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [String] = []
    var calls: [String] { lock.withLock { _calls } }
    var fails = false
    func saveToDesktop(png: Data, date: Date) async throws -> String {
        lock.withLock { _calls.append("desktop \(png.count)") }
        if fails { throw CocoaError(.fileWriteNoPermission) }
        return "Lotse Screenshot.png"
    }
    func copyToClipboard(png: Data) async throws { lock.withLock { _calls.append("clipboard \(png.count)") } }
}

/// `save_screenshot` über den ToolExecutor wie im Agenten.
@Suite struct SaveToolsTests {
    struct Rig {
        let turn = TurnRecord()
        let saver = FakeSaver()
        let log = CallLog()
        let executor: ToolExecutor

        init(png: Data? = Data("PNG".utf8)) {
            let reader = FakeScreenReader()
            reader.screenshotResult = .success(Screenshot(jpeg: Data([1]), captureRect: CGRect(x: 0, y: 0, width: 10, height: 10),
                                                         png: { png }))
            executor = ToolExecutor(
                providers: [SeeTools(reader: reader, turn: turn), SaveTools(turn: turn, saver: saver)],
                policy: { ApprovalPolicy() }, announcer: FakeAnnouncer(log: log), confirmer: FakeConfirmer(log: log), turn: turn)
        }

        func call(_ name: String, _ args: [String: JSONValue] = [:]) async -> ToolResult {
            await executor.execute(ToolCall(id: name, name: name, arguments: .object(args)))
        }
        func save(_ to: String) async -> ToolResult { await call(SaveTools.name, ["to": .string(to)]) }
    }

    @Test func savesLastScreenshotOnDesktopAnnouncedOnly() async {
        let r = Rig()
        await r.executor.beginTurn(userText: "mach einen Screenshot und leg ihn auf den Schreibtisch")
        _ = await r.call("screenshot")
        let result = await r.save("desktop")
        #expect(!result.isError)
        #expect(result.text == "Saved on the Desktop as \"Lotse Screenshot.png\".")
        #expect(r.saver.calls == ["desktop 3"])
        // Kontextzeile und Bild sind Fremdinhalt; trotzdem nur angekündigt, nie gefragt.
        #expect(!r.log.entries.contains("confirm"))
        #expect(r.log.entries.contains("announce"))
    }

    @Test func copiesToClipboard() async {
        let r = Rig()
        await r.executor.beginTurn(userText: "kopier das")
        _ = await r.call("screenshot")
        #expect(await r.save("clipboard").text == "Copied to the clipboard.")
        #expect(r.saver.calls == ["clipboard 3"])
    }

    @Test func needsScreenshotOfThisTurn() async {
        let r = Rig()
        await r.executor.beginTurn(userText: "erster Zug")
        _ = await r.call("screenshot")
        await r.executor.beginTurn(userText: "leg ihn auf den Schreibtisch")
        let result = await r.save("desktop")
        #expect(result.isError)
        #expect(result.text.contains(SaveTools.needsScreenshot))
        #expect(r.saver.calls.isEmpty)
    }

    @Test func rejectsOtherTargets() async {
        let r = Rig()
        await r.executor.beginTurn(userText: "x")
        _ = await r.call("screenshot")
        for to in ["Desktop", "/tmp/x.png", ""] {
            #expect(await r.save(to).text == SaveTools.needsTarget(.string(to)))
        }
        #expect(r.saver.calls.isEmpty)
    }

    /// Der Fehler sagt dem Modell, was falsch war und was erlaubt ist.
    @Test func targetErrorNamesFieldValueAndChoices() async {
        #expect(SaveTools.needsTarget(.string("Desktop")) == #"Invalid arguments for save_screenshot: to must be one of desktop, clipboard (got string "Desktop"). Correct the arguments and call save_screenshot again."#)
        #expect(SaveTools.needsTarget(nil).hasPrefix("Invalid arguments for save_screenshot: to is missing (required): desktop or clipboard."))
    }

    @Test func reportsFailure() async {
        let r = Rig()
        r.saver.fails = true
        await r.executor.beginTurn(userText: "x")
        _ = await r.call("screenshot")
        let result = await r.save("desktop")
        #expect(result.isError)
        #expect(result.text.hasPrefix("Saving failed:"))
    }

    @Test func isAWriteForTheGuard() async {
        let specs = await SaveTools(turn: TurnRecord(), saver: FakeSaver()).specs()
        #expect(specs.map(\.readOnly) == [false])
    }

    /// Neue Datei, nie überschrieben, keiner Verknüpfung am Zielnamen gefolgt.
    @Test func screenshotFileNeverOverwrites() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var c = DateComponents(); c.year = 2026; c.month = 12; c.day = 17; c.hour = 10; c.minute = 43; c.second = 35
        let date = Calendar.current.date(from: c)!
        let outside = dir.appendingPathComponent("outside.png")
        try Data("keep".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("Lotse Screenshot 2026-12-17 10.43.35.png"),
                                                   withDestinationURL: outside)
        let first = try ScreenshotFile.save(Data("A".utf8), in: dir, date: date)
        let second = try ScreenshotFile.save(Data("B".utf8), in: dir, date: date)
        #expect(first == "Lotse Screenshot 2026-12-17 10.43.35 2.png")
        #expect(second == "Lotse Screenshot 2026-12-17 10.43.35 3.png")
        #expect(try Data(contentsOf: dir.appendingPathComponent(first)) == Data("A".utf8))
        #expect(try Data(contentsOf: outside) == Data("keep".utf8))
    }
}
