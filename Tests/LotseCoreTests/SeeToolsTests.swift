import CoreGraphics
import Foundation
import Testing
@testable import LotseCore

@Suite struct SeeToolsTests {
    private func call(_ args: [String: JSONValue] = [:], name: String = "screenshot") -> ToolCall {
        ToolCall(id: "1", name: name, arguments: .object(args))
    }

    @Test func specs() async {
        let specs = await SeeTools(reader: FakeScreenReader()).specs()
        #expect(specs.map(\.name) == ["screenshot"])
        #expect(specs[0].description == "Takes a picture of the front window, of an app's window or of whole displays. Only you see the picture; a copy is kept in the scratchpad (path in the result) for other tools. To give it to the user, call save_screenshot.")
        #expect(specs[0].parameters["properties"]?.objectValue?.keys.sorted() == ["app", "display"])
        #expect(specs[0].parameters["properties"]?["app"]?["type"]?.stringValue == "string")
        #expect(specs[0].parameters["required"] == nil)
    }

    @Test func screenshotOfWholeScreen() async {
        let reader = FakeScreenReader()
        let r = await SeeTools(reader: reader).run(call())
        #expect(r.text == "Screenshot of the whole screen.")
        #expect(r.images == [Data([1, 2, 3])])
        #expect(r.isObservation && !r.isError)
        #expect(reader.calls == ["screenshot"])
    }

    @Test func screenshotOfFrontWindowNamesItMasked() async {
        let reader = FakeScreenReader()
        let frame = CGRect(x: -1800, y: -1200, width: 1000, height: 600)
        reader.screenshotResult = .success(Screenshot(jpeg: Data([1]), captureRect: frame, window: FrontWindow(pid: 1, frame: frame, title: "Click\nTarget\"x")))
        let r = await SeeTools(reader: reader).run(call())
        #expect(r.text == "Screenshot of the window \"Click Target\\\"x\".")
    }

    @Test func screenshotOfAppInBackground() async {
        let reader = FakeScreenReader()
        let w = FrontWindow(pid: 9, frame: CGRect(x: 0, y: 0, width: 10, height: 10), title: "Neuer Tab", app: "Helium")
        reader.appScreenshotResult = .success(Screenshot(jpeg: Data([7]), captureRect: w.frame, window: w, background: true))
        let r = await SeeTools(reader: reader).run(call(["app": .string("  Helium ")]))
        #expect(reader.calls == ["screenshot Helium"])
        #expect(r.text == "Screenshot of the window \"Neuer Tab\" of Helium (in the background).")
        #expect(r.images == [Data([7])] && r.isObservation)
    }

    @Test func emptyAppMeansFrontWindow() async {
        let reader = FakeScreenReader()
        _ = await SeeTools(reader: reader).run(call(["app": .string("  ")]))
        #expect(reader.calls == ["screenshot"])
    }

    @Test func capabilityErrorsReachModel() async {
        for e in [CapabilityError.permissionMissing("Bildschirmaufnahme"), .noWindow(app: "Mail"), .appNotRunning("Mail")] {
            let reader = FakeScreenReader()
            reader.screenshotResult = .failure(e)
            reader.appScreenshotResult = .failure(e)
            for args in [[:], ["app": JSONValue.string("Mail")]] {
                let r = await SeeTools(reader: reader).run(call(args))
                #expect(r.isError && r.text == e.modelText)
            }
        }
    }

    /// Die kleine Vorschau für die Insel geht mit dem Ergebnis hinaus, nie ans Modell (nur `images`).
    @Test func previewTravelsWithTheResult() async {
        let reader = FakeScreenReader()
        #expect(await SeeTools(reader: reader).run(call()).preview == nil)
        reader.screenshotResult = .success(Screenshot(jpeg: Data([1]), captureRect: .zero, preview: Data([9])))
        let r = await SeeTools(reader: reader).run(call())
        #expect(r.preview == Data([9]) && r.images == [Data([1])])
    }

    @Test func modelTexts() {
        #expect(CapabilityError.permissionMissing("Screen Recording").modelText
            == "The permission \"Screen Recording\" is missing. The user has to grant it in the Lotse settings.")
        #expect(CapabilityError.noWindow(app: "Mail").modelText == "\"Mail\" has no open window.")
        #expect(CapabilityError.appNotRunning("Ma\nil").modelText == "No running app \"Ma il\". You can start it with open.")
        #expect(CapabilityError.failed("x").modelText == "x")
    }

    @Test func describeIsLook() async {
        let tools = SeeTools(reader: FakeScreenReader())
        let a = await tools.describe(call())
        let b = await tools.describe(call(["app": .string("Helium")]))
        #expect(a.kind == .look && a.summary == "Schaue auf den Bildschirm")
        #expect(b.kind == .look && b.summary == "Schaue auf das Fenster von Helium")
        #expect(await tools.describe(call(["display": .string(" All")])).summary == "Schaue auf alle Bildschirme")
        #expect(await tools.describe(call(["display": .string("2")])).summary == "Schaue auf den Bildschirm")
    }

    // MARK: Mehrere Bildschirme

    /// MacBook links (vorderes Fenster), Studio Display rechts (Mauszeiger).
    private func twoDisplays() -> FakeScreenReader {
        let reader = FakeScreenReader()
        reader.displayList = DisplayList([
            DisplayInfo(id: 7, name: "Studio Display", frame: CGRect(x: 1512, y: -200, width: 2560, height: 1440)),
            DisplayInfo(id: 3, name: "Built-in Retina Display", frame: CGRect(x: 0, y: 0, width: 1512, height: 982), notch: true),
        ], window: CGRect(x: 100, y: 100, width: 800, height: 600), pointer: CGPoint(x: 2000, y: 300))
        let w = FrontWindow(pid: 1, frame: CGRect(x: 100, y: 100, width: 800, height: 600), title: "Posteingang", app: "Mail")
        reader.screenshotResult = .success(Screenshot(jpeg: Data([1]), captureRect: w.frame, window: w))
        return reader
    }

    static let list = "Displays: 1 \"Built-in Retina Display\" (left, front window); 2 \"Studio Display\" (right, mouse pointer)."

    @Test func frontWindowNamesItsDisplayAndListsAll() async {
        let r = await SeeTools(reader: twoDisplays()).run(call())
        #expect(r.text == "Screenshot of the window \"Posteingang\" on display 1 \"Built-in Retina Display\". " + Self.list)
    }

    @Test func oneDisplayByNumberPositionOrName() async {
        for arg in [JSONValue.string("2"), .number(2), .string("right"), .string("rechts"), .string("studio")] {
            let reader = twoDisplays()
            let r = await SeeTools(reader: reader).run(call(["display": arg]))
            #expect(reader.calls == ["screenshot display 7"], "\(arg)")
            #expect(r.text == "Screenshot of the whole display 2 \"Studio Display\". " + Self.list)
            #expect(r.images == [Data([7])] && r.preview == Data([107]) && r.isObservation)
        }
    }

    @Test func allDisplaysInOrderPreviewOfFrontDisplay() async {
        let reader = twoDisplays()
        let turn = TurnRecord()
        let r = await SeeTools(reader: reader, turn: turn).run(call(["display": .string("all")]))
        #expect(reader.calls == ["screenshot display 3", "screenshot display 7"])
        #expect(r.images == [Data([3]), Data([7])])
        #expect(r.text == "Screenshots of all 2 displays, one picture each in this order: 1 \"Built-in Retina Display\", 2 \"Studio Display\". " + Self.list)
        #expect(r.preview == Data([103]) && turn.screenshot?.jpeg == Data([3]))
    }

    @Test func unknownDisplayIsErrorWithList() async {
        let reader = twoDisplays()
        let r = await SeeTools(reader: reader).run(call(["display": .string("3")]))
        #expect(r.isError && reader.calls.isEmpty)
        #expect(r.text == "Invalid arguments for screenshot: display matches no single display (got \"3\"). Use \"all\", a number (1, 2) or a name from this list. " + Self.list)
    }

    /// Ein Bildschirm: keine Liste, jede Angabe meint das vordere Fenster (wie vorher).
    @Test func singleDisplayStaysAsBefore() async {
        let reader = FakeScreenReader()
        reader.displayList = DisplayList([DisplayInfo(id: 1, name: "Built-in", frame: CGRect(x: 0, y: 0, width: 1512, height: 982))])
        let r = await SeeTools(reader: reader).run(call(["display": .string("right")]))
        #expect(r.text == "Screenshot of the whole screen." && reader.calls == ["screenshot"])
    }

    @Test func unknownToolIsError() async {
        #expect(await SeeTools(reader: FakeScreenReader()).run(call(name: "ui_tree")).isError)
    }

    // MARK: Scratchpad (Freiheit-Design B1)

    @Test func screenshotIsSavedToScratchpadAndNamedInResult() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-see-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let pad = Scratchpad(root: dir)
        let reader = FakeScreenReader()
        reader.screenshotResult = .success(Screenshot(jpeg: Data([1, 2, 3]), captureRect: CGRect(x: 0, y: 0, width: 10, height: 10),
                                                      png: { Data([9, 9]) }))
        let turn = TurnRecord()
        let date = ISO8601DateFormatter().date(from: "2026-12-18T09:30:05Z")!
        let r = await SeeTools(reader: reader, turn: turn, scratch: pad, now: { date }).run(call())
        let files = turn.files
        #expect(files.count == 1)
        let path = try #require(files.first)
        #expect(path.hasPrefix(pad.path + "/screenshot-") && path.hasSuffix(".png"))
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == Data([9, 9]))
        #expect(r.text == "Screenshot of the whole screen. Saved as \(path).")
        #expect(r.images == [Data([1, 2, 3])])
    }

    @Test func withoutPNGTheJPEGIsSaved() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-see-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let turn = TurnRecord()
        _ = await SeeTools(reader: FakeScreenReader(), turn: turn, scratch: Scratchpad(root: dir)).run(call())
        let path = try #require(turn.files.first)
        #expect(path.hasSuffix(".jpg"))
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == Data([1, 2, 3]))
    }

    @Test func everyDisplayGetsItsOwnFile() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-see-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let reader = FakeScreenReader()
        reader.displayList = DisplayList([DisplayInfo(id: 1, name: "A", frame: CGRect(x: 0, y: 0, width: 10, height: 10)),
                                          DisplayInfo(id: 2, name: "B", frame: CGRect(x: 10, y: 0, width: 10, height: 10))])
        let turn = TurnRecord()
        let r = await SeeTools(reader: reader, turn: turn, scratch: Scratchpad(root: dir)).run(call(["display": .string("all")]))
        #expect(turn.files.count == 2)
        #expect(r.text.hasSuffix("Saved as \(turn.files[0]), \(turn.files[1])."))
    }

    @Test func unwritableScratchpadKeepsTheScreenshot() async {
        let turn = TurnRecord()
        let r = await SeeTools(reader: FakeScreenReader(), turn: turn, scratch: Scratchpad(root: URL(fileURLWithPath: "/dev/null/x"))).run(call())
        #expect(!r.isError && r.text == "Screenshot of the whole screen.")
        #expect(turn.files.isEmpty)
    }
}
