import Foundation
import Testing
@testable import LotseCore

@Suite struct OpenToolsTests {
    private func call(_ args: [String: JSONValue] = [:]) -> ToolCall { ToolCall(id: "1", name: "open", arguments: .object(args)) }

    @Test func specs() async {
        let specs = await OpenTools(opener: FakeOpener()).specs()
        #expect(specs.map(\.name) == ["open"])
        #expect(specs[0].parameters["properties"]?.objectValue?.keys.sorted() == ["app", "url"])
    }

    @Test func openAppAndURL() async {
        let opener = FakeOpener()
        let tools = OpenTools(opener: opener)
        #expect(await tools.run(call(["app": .string("Safari")])) == .ok("\"Safari\" is open."))
        #expect(await tools.run(call(["url": .string("https://example.com")])) == .ok("Opened in the browser."))
        #expect(opener.calls == ["app Safari", "url https://example.com"])
    }

    @Test func openerErrorReachesModel() async {
        let opener = FakeOpener()
        opener.error = CapabilityError.failed("App „Foo“ nicht gefunden.")
        #expect(await OpenTools(opener: opener).run(call(["app": .string("Foo")])) == .error("App „Foo“ nicht gefunden."))
    }

    @Test func rejectsOtherSchemesAndGarbage() async {
        let opener = FakeOpener()
        let tools = OpenTools(opener: opener)
        for u in ["file:///etc/passwd", "kein url", "javascript:alert(1)", "https://", "ftp://x.de"] {
            #expect(await tools.run(call(["url": .string(u)])).text.hasPrefix("Invalid arguments for open: url must be an http or https address (got string"), "\(u)")
            #expect(await tools.describe(call(["url": .string(u)])).kind == .invalid, "\(u)")
        }
        #expect(await tools.run(call()) == .error("Invalid arguments for open: app or url is missing (required): the name of an app or an http(s) address. Fill in the missing values (from another tool's result or by asking the user; do not invent them) and call open again."))
        #expect(opener.calls.isEmpty)
    }

    @Test func appRejectsPathsSchemesAndFlags() async {
        let opener = FakeOpener()
        let tools = OpenTools(opener: opener)
        for a in ["/Applications/Evil.app", "../x", "a:b", "x/y", "-n"] {
            #expect(await tools.describe(call(["app": .string(a)])).kind == .invalid, "\(a)")
            #expect(await tools.run(call(["app": .string(a)])).isError, "\(a)")
        }
        #expect(opener.calls.isEmpty)
    }

    @Test func spokenNamesAreResolvedBeforeOpening() async {
        let opener = FakeOpener()
        opener.apps = ["Google Chrome", "Google Drive", "Safari", "Visual Studio Code"]
        let tools = OpenTools(opener: opener)
        #expect(await tools.run(call(["app": .string("chrome")])) == .ok("\"Google Chrome\" is open."))
        #expect(await tools.describe(call(["app": .string("vs code")])).summary == "Öffne App „Visual Studio Code“")
        #expect(await tools.run(call(["app": .string("Google")])) == .error(
            "No installed app is called \"Google\". Did you mean Google Chrome or Google Drive? Call open again with one of these names or ask the user; do not retry the same name."))
        #expect(await tools.run(call(["app": .string("Tracker")])) == .error(
            "No installed app is called \"Tracker\". Open an http(s) address instead if the user meant a website, or ask the user; do not retry the same name."))
        #expect(opener.calls == ["app Google Chrome"])
    }

    @Test func ambiguousNameAsksBack() async {
        let opener = FakeOpener()
        opener.apps = ["Foo Bar", "Baz Bar"]
        #expect(await OpenTools(opener: opener).run(call(["app": .string("bar")])) == .error(
            "\"bar\" matches several apps: Baz Bar, Foo Bar. Ask the user which one, then call open with that exact name."))
        #expect(opener.calls.isEmpty)
    }

    @Test(arguments: ["Safari", "Visual Studio Code", "ClickTarget"])
    func plainNamesAreValid(name: String) {
        #expect(OpenTools.isValidAppName(name))
    }

    @Test(arguments: ["", "/Applications/Safari.app", "../Foo", "file:Foo", "-n", "-a Safari"])
    func pathsSchemesAndFlagsAreRejected(name: String) {
        #expect(!OpenTools.isValidAppName(name))
    }

    @Test func describe() async {
        let tools = OpenTools(opener: FakeOpener())
        let u = await tools.describe(call(["url": .string("https://example.com/x")]))
        #expect(u.kind == .openURL && u.url == "https://example.com/x" && u.summary == "Öffne „https://example.com/x“")
        let a = await tools.describe(call(["app": .string("Safari")]))
        #expect(a.kind == .openApp && a.summary == "Öffne App „Safari“")
    }
}
