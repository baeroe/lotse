import Foundation
import Testing
@testable import LotseCore

/// `open_settings` über den ToolExecutor wie im Agenten.
@Suite struct SettingsToolsTests {
    final class Opened: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        var all: [String] { lock.withLock { items } }
        func add(_ s: String?) { lock.withLock { items.append(s ?? "-") } }
    }

    func rig() -> (ToolExecutor, Opened, CallLog) {
        let opened = Opened(), log = CallLog()
        let executor = ToolExecutor(providers: [SettingsTools(open: { opened.add($0) })], policy: { ApprovalPolicy() },
                                    announcer: FakeAnnouncer(log: log), confirmer: FakeConfirmer(log: log))
        return (executor, opened, log)
    }

    func call(_ e: ToolExecutor, _ args: [String: JSONValue]) async -> ToolResult {
        await e.execute(ToolCall(id: "1", name: SettingsTools.name, arguments: .object(args)))
    }

    @Test func opensTabAnnouncedOnly() async {
        let (e, opened, log) = rig()
        await e.beginTurn(userText: "öffne die Tool-Einstellungen")
        #expect(await call(e, ["tab": .string("tools")]).text == "Settings opened on the tab tools.")
        #expect(await call(e, [:]).text == "Settings opened.")
        #expect(opened.all == ["tools", "-"])
        #expect(log.entries == ["announce", "announce"])
    }

    @Test func rejectsUnknownTab() async {
        let (e, opened, _) = rig()
        await e.beginTurn(userText: "x")
        let r = await call(e, ["tab": .string("secrets")])
        #expect(r.isError)
        #expect(r.text == SettingsTools.unknownTab(.string("secrets")))
        #expect(r.text.contains(#"tab must be one of general, voice"#) && r.text.contains(#"(got string "secrets")"#))
        #expect(opened.all.isEmpty)
    }
}
