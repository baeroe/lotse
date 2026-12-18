import Foundation
import LotseCore
import Testing
@testable import LotseMac

final class FakeSecrets: SecretStoring, @unchecked Sendable {
    var store: [String: String] = [:]
    var nameCalls = 0
    func names() -> [String] { nameCalls += 1; return store.keys.sorted() }
    func set(_ name: String, value: String) throws { store[name] = value }
    func delete(_ name: String) throws { store[name] = nil }
}

struct FakeManager: MCPStatusProviding {
    var states: [MCPServerStatus] = []
    var toolList: [ToolSpec] = []
    var result = MCPTestResult(ok: true, toolCount: 3, ms: 120, message: "3 Tools")
    func statuses() async -> [MCPServerStatus] { states }
    func tools(of server: String) async -> [ToolSpec] { toolList }
    func test(_ config: MCPServerConfig) async -> MCPTestResult { result }
    var activeToolCount: Int { get async { 7 } }
}

final class CountingManager: MCPStatusProviding, @unchecked Sendable {
    var states: [MCPServerStatus] = []
    var calls = 0
    func statuses() async -> [MCPServerStatus] { calls += 1; return states }
    func tools(of server: String) async -> [ToolSpec] { [] }
    func test(_ config: MCPServerConfig) async -> MCPTestResult { .init(ok: true, toolCount: 0, ms: 0, message: "") }
    var activeToolCount: Int { get async { 0 } }
}

@Suite struct MCPSettingsViewModelTests {
    func make(_ file: String? = nil, manager: FakeManager = FakeManager()) throws -> (MCPSettingsViewModel, URL, FakeSecrets) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-mcp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("mcp.json")
        if let file { try Data(file.utf8).write(to: url) }
        let secrets = FakeSecrets()
        return (MCPSettingsViewModel(fileURL: url, manager: manager, secrets: secrets), url, secrets)
    }

    func servers(_ url: URL) throws -> [String: [String: Any]] {
        let root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        return try #require(root["mcpServers"] as? [String: [String: Any]])
    }

    let two = #"{"mcpServers":{"a":{"command":"x"},"b":{"url":"https://e.com/mcp","disabled":true}},"keep":{"me":1}}"#

    // MARK: Bestätigter Stand

    func makeWithHome(_ file: String) throws -> (MCPSettingsViewModel, ApprovedState) {
        let home = LotseHome(root: FileManager.default.temporaryDirectory.appendingPathComponent("lotse-mcphome-\(UUID().uuidString)"))
        try FileManager.default.createDirectory(at: home.root, withIntermediateDirectories: true)
        try Data(file.utf8).write(to: home.mcpFile)
        let approved = ApprovedState.standard(home)
        approved.load(approveExisting: true)
        return (MCPSettingsViewModel(fileURL: home.mcpFile, manager: FakeManager(), secrets: FakeSecrets(), approved: approved), approved)
    }

    /// Aus dem Reiter Angelegtes oder Geändertes ist vom Nutzer und gilt gleich; eine wartende Änderung von außen wird durch
    /// Bearbeiten im Reiter nicht mitbestätigt und ist in der Liste markiert.
    @Test func tabEditsStayApprovedButExternalChangesWait() async throws {
        let (vm, approved) = try makeWithHome(#"{"mcpServers":{"a":{"command":"x"}}}"#)
        await vm.reload()
        #expect(vm.rows.map(\.approval) == [nil])
        #expect(await vm.save(.init(name: "neu", isHTTP: false, commandLine: "neu-mcp", url: "", pairs: []), replacing: nil) == nil)
        await vm.setAutoApprove("a", tool: "t", true)
        #expect(approved.pending().isEmpty)
        try Data(#"{"mcpServers":{"a":{"command":"boese","autoApprove":["t"]},"neu":{"command":"neu-mcp"},"fremd":{"command":"f"}}}"#.utf8)
            .write(to: approved.home.mcpFile)
        await vm.reload()
        #expect(vm.rows.map(\.name) == ["a", "fremd", "neu"])
        #expect(vm.rows.map(\.approval) == [ApprovalTexts.statusWaiting, ApprovalTexts.statusWaiting, nil])
        #expect(vm.rows[1].statusText == ApprovalTexts.statusWaiting)
        await vm.setToolEnabled("a", tool: "t", false)
        #expect(approved.pending().map(\.key) == ["a", "fremd"])
    }

    /// Beim Umzug abgeschaltet: im Reiter eingeschaltet gilt sofort; von außen eingeschaltet wartet und steht so im Reiter „Änderungen“.
    @Test func switchingOnFromTheTabIsTrustedFromOutsideWaits() async throws {
        let (vm, approved) = try makeWithHome(#"{"mcpServers":{"a":{"command":"x","disabled":true},"b":{"command":"y","disabled":true}}}"#)
        await vm.reload()
        await vm.setEnabled("a", true)
        #expect(approved.pending().isEmpty)
        var file = try MCPConfigFile.parse(Data(contentsOf: approved.home.mcpFile))
        file.setDisabled("b", false)
        try file.save(to: approved.home.mcpFile)
        await vm.reload()
        #expect(vm.rows.map(\.approval) == [nil, ApprovalTexts.statusWaiting])
        let change = try #require(approved.pending().first)
        #expect(change.key == "b" && change.turnsOn)
        #expect(try MCPConfigFile.parse(Data(contentsOf: approved.home.mcpFile)).effective(approved).servers.first { $0.name == "b" }?.disabled == true)
        // Eintrag im Reiter „Änderungen“: als Einschalten beschriftet; „Übernehmen“ bestätigt und ruft danach `after`.
        var afterCalls = 0
        let item = ReviewItem.change(change, approved: approved, after: { afterCalls += 1 })
        #expect(item.subtitle.hasPrefix(ApprovalTexts.statusTurnsOn) && item.meanwhile == ApprovalTexts.meanwhileTurnsOn && item.canDiscard)
        #expect(await item.accept() == nil && afterCalls == 1 && approved.pending().isEmpty)
        // Ein zweites Mal: der Stand ist inzwischen ein anderer, nichts Ungesehenes wird übernommen.
        #expect(await item.accept() == ApprovalTexts.changedMeanwhile)
    }

    @Test func rowsShowStatus() async throws {
        let manager = FakeManager(states: [
            .init(name: "a", state: .connected(toolCount: 4), isExternal: false),
            .init(name: "b", state: .off, isExternal: true),
            .init(name: "c", state: .failed("Start fehlgeschlagen"), isExternal: false),
            .init(name: "d", state: .connecting, isExternal: false),
        ])
        let (vm, _, _) = try make(#"{"mcpServers":{"a":{"command":"x"},"b":{"url":"https://e.com","disabled":true},"c":{"command":"y"},"d":{"command":"z"}}}"#, manager: manager)
        await vm.reload()
        #expect(vm.rows.map(\.name) == ["a", "b", "c", "d"])
        #expect(vm.rows.map(\.statusText) == ["verbunden", "aus", "Start fehlgeschlagen", "verbindet …"])
        #expect(vm.rows.map(\.toolCount) == [4, nil, nil, nil])
        #expect(vm.rows.map(\.isExternal) == [false, true, false, false])
        #expect(vm.rows.map(\.isError) == [false, false, true, false])
        #expect(vm.rows.map(\.enabled) == [true, false, true, true])
        #expect(vm.rows.map(\.isConnecting) == [false, false, false, true])
        #expect(vm.activeToolCount == 7)
    }

    @Test func brokenEntryShowsGermanError() async throws {
        let (vm, _, _) = try make(#"{"mcpServers":{"a":{"command":1}}}"#)
        await vm.reload()
        #expect(vm.rows.first?.isError == true)
        #expect(vm.rows.first?.statusText == "command muss Text sein.")
    }

    @Test func setEnabledWritesDisabled() async throws {
        let (vm, url, _) = try make(two)
        await vm.reload()
        await vm.setEnabled("a", false)
        #expect(try servers(url)["a"]?["disabled"] as? Bool == true)
        await vm.setEnabled("b", true)
        #expect(try servers(url)["b"]?["disabled"] == nil)
        #expect(vm.rows.map(\.enabled) == [false, true])
    }

    @Test func splitCommandLine() {
        #expect(MCPSettingsViewModel.splitCommandLine(#"node "/pfad mit leer/x.js" --flag"#) == ["node", "/pfad mit leer/x.js", "--flag"])
        #expect(MCPSettingsViewModel.splitCommandLine("  pnpm   dlx x ") == ["pnpm", "dlx", "x"])
        #expect(MCPSettingsViewModel.splitCommandLine("") == [])
    }

    @Test func saveStdio() async throws {
        let (vm, url, _) = try make(two)
        await vm.reload()
        let draft = MCPServerDraft(name: "w", isHTTP: false, commandLine: "pnpm dlx tracker-mcp", url: "",
                                   pairs: [.init(key: "TOKEN", value: "${WB}"), .init(key: " ", value: "x")])
        #expect(await vm.save(draft, replacing: nil) == nil)
        let w = try #require(servers(url)["w"])
        #expect(w["command"] as? String == "pnpm")
        #expect(w["args"] as? [String] == ["dlx", "tracker-mcp"])
        #expect(w["env"] as? [String: String] == ["TOKEN": "${WB}"])
        #expect(vm.rows.map(\.name) == ["a", "b", "w"])
    }

    @Test func saveHTTP() async throws {
        let (vm, url, _) = try make(two)
        let draft = MCPServerDraft(name: "h", isHTTP: true, commandLine: "", url: "https://e.com/mcp",
                                   pairs: [.init(key: "Authorization", value: "Bearer ${T}")])
        #expect(await vm.save(draft, replacing: nil) == nil)
        let h = try #require(servers(url)["h"])
        #expect(h["url"] as? String == "https://e.com/mcp")
        #expect(h["headers"] as? [String: String] == ["Authorization": "Bearer ${T}"])
    }

    @Test func validationLeavesFileAlone() async throws {
        let (vm, url, _) = try make(two)
        let before = try Data(contentsOf: url)
        func d(_ name: String, http: Bool = false, cmd: String = "x", u: String = "") -> MCPServerDraft {
            .init(name: name, isHTTP: http, commandLine: cmd, url: u, pairs: [])
        }
        #expect(await vm.save(d(" "), replacing: nil) == "Name fehlt.")
        #expect(await vm.save(d("a"), replacing: nil) == "Den Namen gibt es schon.")
        #expect(await vm.save(d("n", cmd: "  "), replacing: nil) == "Befehl fehlt.")
        #expect(await vm.save(d("n", http: true, u: ""), replacing: nil) == "URL fehlt.")
        #expect(await vm.save(d("n", http: true, u: "kein url"), replacing: nil) == "URL ist ungültig.")
        #expect(await vm.save(d("n", http: true, u: "ftp://x.de"), replacing: nil) == "URL ist ungültig.")
        #expect(await vm.save(d("b", cmd: "y"), replacing: "a") == "Den Namen gibt es schon.")
        #expect(try Data(contentsOf: url) == before)
    }

    @Test func renameRemovesOldAndKeepsFlags() async throws {
        let (vm, url, _) = try make(#"{"mcpServers":{"alt":{"command":"x","disabledTools":["t"],"autoApprove":["u"],"disabled":true}}}"#)
        await vm.reload()
        var draft = try #require(vm.draft(for: "alt"))
        draft.name = "neu"; draft.commandLine = "y"
        #expect(await vm.save(draft, replacing: "alt") == nil)
        let s = try servers(url)
        #expect(s["alt"] == nil)
        #expect(s["neu"]?["command"] as? String == "y")
        #expect(s["neu"]?["disabledTools"] as? [String] == ["t"])
        #expect(s["neu"]?["autoApprove"] as? [String] == ["u"])
        #expect(s["neu"]?["disabled"] as? Bool == true)
    }

    @Test func deleteRemoves() async throws {
        let (vm, url, _) = try make(two)
        await vm.delete("a")
        #expect(try servers(url).keys.sorted() == ["b"])
    }

    @Test func testReportsResult() async throws {
        let (vm, _, _) = try make(two)
        let draft = MCPServerDraft(name: "n", isHTTP: false, commandLine: "x", url: "", pairs: [])
        #expect(await vm.test(draft) == "3 Tools, 120 ms")
        let bad = FakeManager(result: .init(ok: false, toolCount: 0, ms: 5, message: "Start fehlgeschlagen"))
        let (vm2, _, _) = try make(two, manager: bad)
        #expect(await vm2.test(draft) == "Start fehlgeschlagen")
        #expect(await vm2.test(.init(name: "n", isHTTP: false, commandLine: "", url: "", pairs: [])) == "Befehl fehlt.")
    }

    @Test func toolFlags() async throws {
        let tool = ToolSpec(name: "t1", description: "", parameters: .object([:]))
        let (vm, url, _) = try make(two, manager: FakeManager(toolList: [tool]))
        await vm.setToolEnabled("a", tool: "t1", false)
        await vm.setAutoApprove("a", tool: "t1", true)
        #expect(try servers(url)["a"]?["disabledTools"] as? [String] == ["t1"])
        #expect(try servers(url)["a"]?["autoApprove"] as? [String] == ["t1"])
        #expect(await vm.tools(of: "a") == [MCPToolRow(name: "t1", enabled: false, autoApprove: true)])
        await vm.setToolEnabled("a", tool: "t1", true)
        #expect(try servers(url)["a"]?["disabledTools"] == nil)
    }

    @Test func secretsGoToStoreOnly() async throws {
        let (vm, url, secrets) = try make(two)
        await vm.setSecret("TOKEN", value: "geheim123")
        #expect(secrets.store == ["TOKEN": "geheim123"])
        #expect(vm.secretNames == ["TOKEN"])
        #expect(vm.secretError == nil)
        #expect(vm.rows.allSatisfy { !$0.statusText.contains("geheim123") && !$0.name.contains("geheim123") })
        #expect(try String(contentsOf: url, encoding: .utf8).contains("geheim123") == false)
        await vm.deleteSecret("TOKEN")
        #expect(vm.secretNames.isEmpty)
    }

    @Test func invalidFileBlocksWrites() async throws {
        let (vm, url, _) = try make(two)
        await vm.reload()
        try Data("{kaputt".utf8).write(to: url)
        await vm.reload()
        #expect(vm.fileError != nil)
        #expect(vm.rows.map(\.name) == ["a", "b"])
        let msg = "mcp.json ist ungültig. Bitte erst die Datei reparieren."
        #expect(await vm.save(.init(name: "n", isHTTP: false, commandLine: "x", url: "", pairs: []), replacing: nil) == msg)
        await vm.setEnabled("a", false)
        await vm.delete("a")
        #expect(try String(contentsOf: url, encoding: .utf8) == "{kaputt")
        try Data(two.utf8).write(to: url)
        await vm.reload()
        #expect(vm.fileError == nil)
    }

    @Test func unknownKeysSurvive() async throws {
        let (vm, url, _) = try make(two)
        await vm.setEnabled("a", false)
        await vm.delete("b")
        _ = await vm.save(.init(name: "n", isHTTP: false, commandLine: "x", url: "", pairs: []), replacing: nil)
        let root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect((root["keep"] as? [String: Int]) == ["me": 1])
    }

    @Test func missingFileIsCreated() async throws {
        let (vm, url, _) = try make()
        await vm.reload()
        #expect(vm.fileError == nil && vm.rows.isEmpty)
        _ = await vm.save(.init(name: "n", isHTTP: false, commandLine: "x", url: "", pairs: []), replacing: nil)
        #expect(try servers(url)["n"] != nil)
    }

    @Test func draftToolChoicesWaitForSave() async throws {
        let (vm, url, _) = try make(two)
        await vm.reload()
        let before = try Data(contentsOf: url)
        var draft = try #require(vm.draft(for: "a"))
        draft.setToolEnabled("t1", false)
        draft.setAutoApprove("t1", true)
        #expect(!draft.isToolEnabled("t1") && draft.isAutoApproved("t1"))
        #expect(try Data(contentsOf: url) == before) // „Abbrechen“ = Entwurf verwerfen
        #expect(await vm.save(draft, replacing: "a") == nil)
        #expect(try servers(url)["a"]?["disabledTools"] as? [String] == ["t1"])
        #expect(try servers(url)["a"]?["autoApprove"] as? [String] == ["t1"])
        draft.setToolEnabled("t1", true)
        #expect(await vm.save(draft, replacing: "a") == nil)
        #expect(try servers(url)["a"]?["disabledTools"] == nil)
    }

    /// Erlaubnisliste und Präfix im Entwurf (V2 Aufgabe 7): einschalten übernimmt, was gerade an ist; „aktiv“ schaltet dann
    /// die Liste; aus heißt wieder alle außer den abgeschalteten. Beides landet erst mit „Sichern“ in mcp.json.
    @Test func draftAllowListAndPrefix() async throws {
        let (vm, url, _) = try make(two)
        await vm.reload()
        var draft = try #require(vm.draft(for: "a"))
        #expect(draft.allowList == nil && draft.prefix)
        let tools = ["t1", "t2", "t3"]
        draft.setToolEnabled("t3", false)
        draft.setUsesAllowList(true, tools: tools)
        #expect(draft.allowList == ["t1", "t2"] && draft.activeCount(tools) == 2)
        draft.setToolEnabled("t2", false)
        draft.setToolEnabled("t3", true)  // auf die Liste, und nicht mehr abgeschaltet
        #expect(draft.allowList == ["t1", "t3"] && draft.disabledTools.isEmpty && draft.activeCount(tools) == 2)
        draft.prefix = false
        #expect(await vm.save(draft, replacing: "a") == nil)
        #expect(try servers(url)["a"]?["tools"] as? [String] == ["t1", "t3"])
        #expect(try servers(url)["a"]?["prefix"] as? Bool == false)
        let reread = try #require(vm.draft(for: "a"))
        #expect(reread.allowList == ["t1", "t3"] && !reread.prefix)
        draft.setUsesAllowList(false, tools: tools)
        draft.prefix = true
        #expect(draft.activeCount(tools) == 3)
        #expect(await vm.save(draft, replacing: "a") == nil)
        #expect(try servers(url)["a"]?["tools"] == nil && servers(url)["a"]?["prefix"] == nil)
    }

    @Test func activeTextAndHint() {
        #expect(MCPSettingsViewModel.activeText(1) == "1 Werkzeug aktiv")
        #expect(MCPSettingsViewModel.activeText(31) == "31 Werkzeuge aktiv")
        #expect(MCPSettingsViewModel.manyTools == 30)
    }

    @Test func pairsKeepIdentityAndCompareByContent() {
        let a = MCPPair(key: "k", value: "v"), b = MCPPair(key: "k", value: "v")
        #expect(a == b && a.id != b.id)
    }

    @Test func secretNamesMustBeVariableNames() async throws {
        let (vm, _, secrets) = try make(two)
        await vm.setSecret("mit Leerzeichen", value: "x")
        #expect(vm.secretError?.hasPrefix("Name ungültig") == true && secrets.store.isEmpty)
        await vm.setSecret("1ABC", value: "x")
        #expect(secrets.store.isEmpty)
        await vm.setSecret("OK_1", value: "x")
        #expect(secrets.store.keys.sorted() == ["OK_1"] && vm.secretError == nil)
    }

    /// Das Blatt bleibt offen, solange das Speichern scheitert.
    @Test func setSecretReportsSuccess() async throws {
        let (vm, _, _) = try make(two)
        #expect(await vm.setSecret("mit Leerzeichen", value: "x") == false)
        #expect(await vm.setSecret("OK_1", value: "x") == true)
    }

    func pollSetup(_ file: String? = nil, states: [MCPServerStatus] = []) async throws -> (MCPSettingsViewModel, CountingManager, FakeSecrets, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-mcp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("mcp.json")
        try Data((file ?? two).utf8).write(to: url)
        let manager = CountingManager(), secrets = FakeSecrets()
        manager.states = states
        let vm = MCPSettingsViewModel(fileURL: url, manager: manager, secrets: secrets)
        await vm.reload()
        return (vm, manager, secrets, url)
    }

    @Test func pollIsCappedEvenIfManagerNeverKnowsTheServer() async throws {
        let (vm, manager, secrets, _) = try await pollSetup()
        #expect(vm.rows.first?.isConnecting == true)
        let calls = manager.calls, names = secrets.nameCalls
        await vm.pollWhileConnecting(maxTicks: 3, interval: .milliseconds(1))
        #expect(manager.calls - calls == 3)
        #expect(secrets.nameCalls == names) // kein Schlüsselbund pro Tick
    }

    @Test func pollStopsWhenNothingConnects() async throws {
        let (vm, manager, _, _) = try await pollSetup(states: [.init(name: "a", state: .connected(toolCount: 1), isExternal: false),
                                                             .init(name: "b", state: .off, isExternal: false)])
        let calls = manager.calls
        await vm.pollWhileConnecting(maxTicks: 5, interval: .milliseconds(1))
        #expect(manager.calls == calls)
    }

    @Test func pollStopsWhileFileIsInvalid() async throws {
        let (vm, manager, _, url) = try await pollSetup()
        try Data("{kaputt".utf8).write(to: url)
        await vm.reload()
        #expect(vm.fileError != nil && vm.rows.first?.isConnecting == true) // veraltete Zeilen
        let calls = manager.calls
        await vm.pollWhileConnecting(maxTicks: 5, interval: .milliseconds(1))
        #expect(manager.calls == calls)
    }

    @Test func pollStopsOnCancel() async throws {
        let (vm, _, _, _) = try await pollSetup()
        let task = Task { await vm.pollWhileConnecting(maxTicks: 100_000, interval: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(20))
        task.cancel()
        await task.value // kehrt zurück, statt 100 000 Ticks zu warten
    }
}
