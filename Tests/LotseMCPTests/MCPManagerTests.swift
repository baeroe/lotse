import Foundation
import Testing
import LotseCore
@testable import LotseMCP

private func spec(_ n: String, _ d: String = "d") -> ToolSpec {
    ToolSpec(name: n, description: d, parameters: .object(["type": .string("object")]))
}
private func stdio(_ name: String, env: [String: String] = [:], disabled: Bool = false,
                   disabledTools: [String] = [], autoApprove: [String] = []) -> MCPServerConfig {
    .init(name: name, transport: .stdio(command: "x", args: [], env: env), disabled: disabled,
          disabledTools: disabledTools, autoApprove: autoApprove)
}
private func file(_ servers: [MCPServerConfig]) throws -> MCPConfigFile {
    var f = MCPConfigFile.empty
    for s in servers { f.upsert(s) }
    return f
}
private func resolver(_ vars: [String: String] = [:]) -> VariableResolver { .init(lookups: [{ vars[$0] }]) }
private func call(_ name: String, _ args: JSONValue = .object([:])) -> ToolCall { .init(id: "1", name: name, arguments: args) }

struct MCPManagerTests {
    func make(_ c: FakeConnector, vars: [String: String] = [:], onChange: @escaping @Sendable () async -> Void = {}) -> MCPManager {
        MCPManager(connector: c, resolver: resolver(vars), environment: [:], onChange: onChange)
    }

    @Test func connectsActiveNotDisabled() async throws {
        let c = FakeConnector(); c.toolsByServer = ["a": [spec("x"), spec("y")], "b": [spec("z")]]
        let m = make(c)
        await m.apply(try file([stdio("a"), stdio("b", disabled: true)]))
        #expect(await m.statuses().map(\.state) == [.connected(toolCount: 2), .off])
        #expect(c.count("b") == 0)
        #expect(await m.activeToolCount == 2)
    }

    @Test func specsNamespacedSanitizedCappedFiltered() async throws {
        let c = FakeConnector()
        let long = String(repeating: "t", count: 100)
        c.toolsByServer = ["my server": [spec("do.it", "Beschr"), spec("hidden"), spec(long)]]
        let m = make(c)
        await m.apply(try file([stdio("my server", disabledTools: ["hidden"])]))
        let specs = await m.specs()
        #expect(specs.count == 2)
        #expect(specs[0] == ToolSpec(name: "my_server_do_it", description: "Beschr", parameters: .object(["type": .string("object")])))
        #expect(specs[1].name.count == 64)
        #expect(await m.originalName(of: "my_server_do_it")?.tool == "do.it")
        #expect(await m.originalName(of: "my_server_hidden") == nil)
        #expect(await m.tools(of: "my server").count == 3)  // ungefiltert
    }

    @Test func foreignDescriptionAndSchemaAreBounded() async throws {
        let c = FakeConnector()
        let huge = JSONValue.object(["description": .string(String(repeating: "x", count: 100_000))])
        c.toolsByServer = ["a": [ToolSpec(name: "t", description: String(repeating: "d", count: 5000), parameters: huge)]]
        let m = make(c)
        await m.apply(try file([stdio("a")]))
        let s = await m.specs()[0]
        #expect(s.description.count <= 1100)
        #expect((try s.parameters.encoded().count) < 20_000)
    }

    @Test func runUsesOriginalNameAndUnknownFails() async throws {
        let c = FakeConnector(); c.toolsByServer = ["my server": [spec("do.it")]]
        let m = make(c)
        await m.apply(try file([stdio("my server")]))
        let r = await m.run(call("my_server_do_it", .object(["q": .string("1")])))
        #expect(!r.isError)
        #expect(c.session("my server")?.calls.first?.0 == "do.it")
        #expect(await m.run(call("nope")).isError)
    }

    @Test func builtInNameIsNotRoutedToMCP() async throws {
        let c = FakeConnector(); c.toolsByServer = ["a": [spec("open")]]
        let m = make(c)
        await m.apply(try file([stdio("a")]))
        #expect(await m.specs().map(\.name) == ["a_open"])
        #expect(await m.run(call("open")).isError)
        #expect(c.session("a")?.calls.isEmpty == true)
        #expect(await m.describe(call("open")).kind == .invalid)
    }

    @Test func longResultTruncatedImagesKept() async throws {
        let c = FakeConnector(); c.toolsByServer = ["a": [spec("t")]]
        c.customize = { $0.result = .ok(String(repeating: "x", count: 9000), images: [Data([1])]) }
        let m = make(c)
        await m.apply(try file([stdio("a")]))
        let r = await m.run(call("a_t"))
        #expect(r.text == String(repeating: "x", count: 8000) + " … [truncated]")
        #expect(r.images == [Data([1])])
        #expect(r.isObservation)
    }

    @Test func describeAndAutoApprove() async throws {
        let c = FakeConnector(); c.toolsByServer = ["tracker": [spec("search"), spec("write")]]
        let m = make(c)
        await m.apply(try file([stdio("tracker", autoApprove: ["search"])]))
        let d = await m.describe(call("tracker_search"))
        #expect(d.kind == .mcp && d.summary == "MCP tracker: search" && d.mcpAutoApproved)
        #expect(await m.describe(call("tracker_write")).mcpAutoApproved == false)
        await m.apply(try file([stdio("tracker", autoApprove: ["*"])]))
        #expect(await m.describe(call("tracker_write")).mcpAutoApproved)
    }

    @Test func missingVariableFailsWithoutConnecting() async throws {
        let c = FakeConnector()
        let m = make(c)
        await m.apply(try file([stdio("tracker", env: ["T": "${TRACKER_TOKEN}"])]))
        #expect(await m.statuses().first?.state == .failed("Variable TRACKER_TOKEN fehlt."))
        #expect(c.connected.isEmpty)
    }

    @Test func configErrorsBecomeFailed() async throws {
        let c = FakeConnector()
        let f = try MCPConfigFile.parse(Data(#"{"mcpServers":{"kaputt":{"args":[]}}}"#.utf8))
        let m = make(c)
        await m.apply(f)
        #expect(await m.statuses() == [.init(name: "kaputt", state: .failed("command oder url fehlt."), isExternal: false)])
    }

    /// `extern` richtet sich nach dem Eintrag in der Datei, nicht nach dem eingesetzten Wert.
    @Test func externalMarkUsesUnresolvedURL() async throws {
        let c = FakeConnector()
        let m = make(c, vars: ["HOST": "127.0.0.1"])
        await m.apply(try file([
            .init(name: "lokal", transport: .http(url: "http://127.0.0.1:8765/mcp", headers: [:])),
            .init(name: "variabel", transport: .http(url: "http://${HOST}/mcp", headers: [:])),
        ]))
        #expect(await m.statuses().map(\.isExternal) == [false, true])
    }

    /// Beim Beenden der App: alle Sitzungen zu, Zustand leer, auch ein gerade laufender Start endet geschlossen.
    @Test(.timeLimit(.minutes(1))) func shutdownClosesAllAndClears() async throws {
        let c = FakeConnector(); c.toolsByServer = ["a": [spec("t")], "b": [spec("t")]]
        let m = make(c)
        await m.apply(try file([stdio("a")]))
        let g = Gate(); c.hold("b", g)
        let pending = Task { await m.apply(try! file([stdio("a"), stdio("b")])) }
        await g.untilWaiting(1)
        let done = Task { await m.shutdown() }
        // `shutdown` leert den Zustand vor dem Warten: erst dann den hängenden Start freigeben.
        while await !m.statuses().isEmpty { await Task.yield() }
        g.open()
        await done.value
        #expect(c.sessions("a").allSatisfy(\.closed) && c.sessions("b").allSatisfy(\.closed))
        #expect(c.connected.count == 2)
        #expect(await m.statuses().isEmpty)
        #expect(await m.specs().isEmpty)
        await pending.value
        await m.apply(try file([stdio("a")]))   // danach startet nichts mehr
        #expect(c.count("a") == 1)
    }

    @Test func connectorFailureIsolated() async throws {
        let c = FakeConnector(); c.toolsByServer = ["ok": [spec("t")]]; c.failing = ["bad": "Boom"]
        let m = make(c)
        await m.apply(try file([stdio("bad"), stdio("ok")]))
        #expect(await m.statuses().map(\.state) == [.failed("Boom"), .connected(toolCount: 1)])
    }

    @Test func describeCarriesCompactArguments() async throws {
        let c = FakeConnector(); c.toolsByServer = ["tracker": [spec("delete")]]
        let m = make(c)
        await m.apply(try file([stdio("tracker")]))
        let d = await m.describe(call("tracker_delete", .object(["id": .string("BLOG-1"), "force": .bool(true)])))
        #expect(d.text == #"{"force":true,"id":"BLOG-1"}"#)
    }

    @Test func resultRedactsSecrets() async throws {
        let c = FakeConnector(); c.toolsByServer = ["a": [spec("t")]]
        c.customize = { $0.result = .ok("token=s3cret-token und " + Data("s3cret-token".utf8).base64EncodedString()) }
        let m = make(c, vars: ["TOK": "s3cret-token"])
        await m.apply(try file([stdio("a", env: ["T": "${TOK}"])]))
        let r = await m.run(call("a_t"))
        #expect(r.text == "token=*** und ***")
    }

    /// Dieselbe Liste schwärzt auch das Messprotokoll.
    @Test func redactionsForTrace() async throws {
        let c = FakeConnector(); c.toolsByServer = ["a": [spec("t")]]
        let m = make(c, vars: ["TOK": "s3cret-token"])
        await m.apply(try file([stdio("a", env: ["T": "${TOK}"])]))
        let r = await m.redactions()
        #expect(r.contains("s3cret-token") && r.contains(Data("s3cret-token".utf8).base64EncodedString()))
    }

    @Test func failureMessageRedactsSecretsAndIsCapped() async throws {
        let c = FakeConnector(); c.failing = ["a": "auth s3cret-token failed " + String(repeating: "z", count: 1000)]
        let m = make(c, vars: ["TOK": "s3cret-token"])
        await m.apply(try file([stdio("a", env: ["T": "${TOK}"])]))
        guard case .failed(let msg) = await m.statuses().first?.state else { Issue.record("kein failed"); return }
        #expect(!msg.contains("s3cret-token"))
        #expect(msg.count <= 400)
    }

    @Test func reapplyRestartsOnlyWhatChanged() async throws {
        let c = FakeConnector(); c.toolsByServer = ["a": [spec("t")], "b": [spec("t")], "c": [spec("t")]]
        let m = make(c)
        await m.apply(try file([stdio("a"), stdio("b"), stdio("c")]))
        let b1 = c.session("b")!
        await m.apply(try file([stdio("a"), stdio("b", env: ["X": "1"])]))
        #expect(c.count("a") == 1)
        #expect(c.count("b") == 2 && b1.closed)
        #expect(c.session("c")!.closed)
        #expect(await m.statuses().map(\.name) == ["a", "b"])
    }

    /// Erlaubnisliste und Präfix (V2 Aufgabe 7): ohne Präfix der Originalname, bei Kollision mit einem festen Werkzeug
    /// (`specs(avoiding:)`) doch mit Präfix; die Liste gilt ohne Neustart; `readOnlyHint` landet in `ToolSpec.readOnly`.
    @Test func allowListPrefixAndCollisions() async throws {
        let c = FakeConnector()
        let search = ToolSpec(name: "tracker_search", description: "d", parameters: .object(["type": .string("object")]), readOnly: true)
        c.toolsByServer = ["gw": [search, spec("open"), spec("tracker_delete")]]
        let m = make(c)
        let gw = MCPServerConfig(name: "gw", transport: .stdio(command: "x", args: [], env: [:]), prefix: false)
        await m.apply(try file([gw]))
        #expect(await m.yieldsNames)
        let names = await m.specs(avoiding: ["open", "screenshot"]).map(\.name)
        #expect(names == ["tracker_search", "gw_open", "tracker_delete"], "\(names)")
        #expect(await m.originalName(of: "gw_open")?.tool == "open")
        // Über den Executor (Existenzial): MCP weicht den festen Werkzeugen aus.
        let ex = ToolExecutor(providers: [BuiltIn(), m], policy: { ApprovalPolicy() }, announcer: Silent(), confirmer: Silent())
        #expect(await ex.specs().map(\.name) == ["open", "tracker_search", "gw_open", "tracker_delete"])
        let specs = await m.specs()
        #expect(specs.first { $0.name == "tracker_search" }?.readOnly == true)
        #expect(specs.first { $0.name == "tracker_delete" }?.readOnly == false)
        var restricted = gw
        restricted.tools = ["tracker_search"]
        await m.apply(try file([restricted]))
        #expect(c.count("gw") == 1)
        #expect(await m.specs().map(\.name) == ["tracker_search"])
        #expect(await m.describe(call("tracker_delete")).kind == .invalid)
        #expect(await m.activeToolCount == 1)
    }

    /// Ein später verbundener Server benennt kein schon angebotenes Werkzeug um (prefix false, gleicher Name).
    @Test func laterServerDoesNotRenameExposedTools() async throws {
        let c = FakeConnector(); c.toolsByServer = ["a": [spec("search")], "b": [spec("search")]]
        let m = make(c)
        func cfg(_ n: String) -> MCPServerConfig { MCPServerConfig(name: n, transport: .stdio(command: "x", args: [], env: [:]), prefix: false) }
        await m.apply(try file([cfg("b")]))
        #expect(await m.specs().map(\.name) == ["search"])
        await m.apply(try file([cfg("a"), cfg("b")]))
        #expect(await m.specs().map(\.name) == ["a_search", "search"])
        #expect(await m.originalName(of: "search")?.server == "b")
    }

    @Test func autoApproveAndDisabledToolsChangeWithoutRestart() async throws {
        let c = FakeConnector(); c.toolsByServer = ["a": [spec("t"), spec("u")]]
        let m = make(c)
        await m.apply(try file([stdio("a")]))
        await m.apply(try file([stdio("a", disabledTools: ["u"], autoApprove: ["t"])]))
        #expect(c.count("a") == 1 && c.session("a")?.closed == false)
        #expect(await m.specs().map(\.name) == ["a_t"])
        #expect(await m.describe(call("a_t")).mcpAutoApproved)
    }

    @Test func crashedServerReportsFailsAndReconnects() async throws {
        let c = FakeConnector(); c.toolsByServer = ["tracker": [spec("t")], "b": [spec("t")]]
        c.customize = { $0.callError = FakeFailure(description: "EOF") }
        let m = make(c)
        let f = try file([stdio("tracker"), stdio("b")])
        await m.apply(f)
        let r = await m.run(call("tracker_t"))
        #expect(r.isError && r.text == "MCP server tracker does not respond: EOF. Nothing was done. Do not retry now; tell the user the service is not reachable.")
        #expect(await m.statuses().first { $0.name == "tracker" }?.state == .failed("EOF"))
        #expect(await m.specs().map(\.name) == ["b_t"])
        c.customize = nil
        await m.apply(f)
        #expect(c.count("tracker") == 2)
        #expect(c.count("b") == 1)
        #expect(await m.statuses().first { $0.name == "tracker" }?.state == .connected(toolCount: 1))
    }

    @Test func testConfigClosesSession() async throws {
        let c = FakeConnector(); c.toolsByServer = ["t": [spec("a"), spec("b"), spec("c")]]
        let m = make(c)
        let r = await m.test(stdio("t"))
        #expect(r.ok && r.toolCount == 3 && r.message == "3 Tools")
        #expect(c.session("t")?.closed == true)
        c.failing = ["t": "kaputt"]
        let r2 = await m.test(stdio("t"))
        #expect(!r2.ok && r2.message == "kaputt")
    }

    @Test func onChangeOnlyWhenToolsChange() async throws {
        let c = FakeConnector(); c.toolsByServer = ["a": [spec("t")]]
        let n = Counter()
        let m = make(c) { await n.bump() }
        let f = try file([stdio("a")])
        await m.apply(f)
        #expect(await n.value == 1)
        await m.apply(f)
        #expect(await n.value == 1)
        await m.apply(try file([stdio("a", autoApprove: ["t"])]))
        #expect(await n.value == 1)
        await m.apply(.empty)
        #expect(await n.value == 2)
    }

    // MARK: Review Runde 1

    @Test func listToolsFailureClosesSession() async throws {
        let c = FakeConnector(); c.customize = { $0.listError = FakeFailure(description: "kein Listing") }
        let m = make(c)
        await m.apply(try file([stdio("a")]))
        #expect(c.session("a")?.closed == true)
        #expect(await m.statuses().first?.state == .failed("kein Listing"))
    }

    @Test func concurrentApplyStartsOnce() async throws {
        let c = FakeConnector(); c.toolsByServer = ["a": [spec("t")]]
        let m = make(c); let f = try file([stdio("a")])
        let g = Gate(); c.hold("a", g)
        let t = Task { await m.apply(f) }
        await g.untilWaiting(1)
        await m.apply(f)
        #expect(await m.statuses().first?.state == .connecting)
        g.open(); await t.value
        #expect(c.count("a") == 1)
        #expect(await m.statuses().first?.state == .connected(toolCount: 1))
    }

    @Test func supersededStartIsClosedAndDoesNotTouchState() async throws {
        let c = FakeConnector(); c.toolsByServer = ["a": [spec("t")]]
        let m = make(c)
        let g = Gate(); c.hold("a", g)
        let t = Task { await m.apply(try! file([stdio("a", env: ["X": "1"])])) }
        await g.untilWaiting(1)
        await m.apply(try file([stdio("a", env: ["X": "2"])]))
        g.open(); await t.value
        let all = c.connected.filter { $0.0.name == "a" }
        #expect(all.count == 2)
        for (cfg, sess) in all {   // nur die Sitzung der alten Konfiguration (X=1) wird geschlossen
            if case .stdio(_, _, let env) = cfg.transport { #expect(sess.closed == (env["X"] == "1")) }
        }
        #expect(await m.statuses().first?.state == .connected(toolCount: 1))
    }

    @Test func lateFailureOfOlderStartIsIgnored() async throws {
        let c = FakeConnector(); c.toolsByServer = ["a": [spec("t")]]
        let m = make(c)
        let g = Gate(); c.hold("a", g)
        let t = Task { await m.apply(try! file([stdio("a", env: ["X": "1"])])) }
        await g.untilWaiting(1)
        await m.apply(try file([stdio("a", env: ["X": "2"])]))
        c.failing = ["a": "Boom"]
        g.open(); await t.value
        #expect(await m.statuses().first?.state == .connected(toolCount: 1))
        #expect(c.session("a")?.closed == false)
    }

    @Test func disabledDuringConnectLeavesNoLiveSession() async throws {
        let c = FakeConnector(); c.toolsByServer = ["a": [spec("t")]]
        let m = make(c)
        let g = Gate(); c.hold("a", g)
        let t = Task { await m.apply(try! file([stdio("a")])) }
        await g.untilWaiting(1)
        await m.apply(try file([stdio("a", disabled: true)]))
        g.open(); await t.value
        #expect(c.session("a")?.closed == true)
        #expect(await m.statuses().first?.state == .off)
        #expect(await m.specs().isEmpty)
    }

    @Test func crashHandlerLeavesReloadedSessionAlone() async throws {
        let c = FakeConnector(); c.toolsByServer = ["a": [spec("t")]]
        let g = Gate(); let first = Once()
        c.customize = { s in if first.take() { s.callGate = g; s.callError = FakeFailure(description: "EOF") } }
        let m = make(c)
        await m.apply(try file([stdio("a", env: ["X": "1"])]))
        let t = Task { await m.run(call("a_t")) }
        await g.untilWaiting(1)
        await m.apply(try file([stdio("a", env: ["X": "2"])]))
        g.open()
        let r = await t.value
        #expect(r.isError)
        #expect(c.sessions("a")[1].closed == false)
        #expect(await m.statuses().first?.state == .connected(toolCount: 1))
        #expect(await m.specs().map(\.name) == ["a_t"])
    }

    @Test func redactsSubstitutedValuesInAllFormsButKeepsUrl() async throws {
        let token = "a b&c-token"
        let b64 = Data(token.utf8).base64EncodedString()
        let c = FakeConnector()
        c.failing = ["a": "http://example.com/mcp abgelehnt: \(token) / a%20b%26c-token / \(b64)"]
        let m = make(c, vars: ["TOKEN": token])
        let cfg = MCPServerConfig(name: "a", transport: .http(url: "http://example.com/mcp", headers: ["Authorization": "Bearer ${TOKEN}"]))
        await m.apply(try file([cfg]))
        guard case .failed(let msg) = await m.statuses().first?.state else { Issue.record("kein failed"); return }
        #expect(msg.contains("http://example.com/mcp"))
        #expect(!msg.contains(token) && !msg.contains("a%20b%26c-token") && !msg.contains(b64))
    }

    @Test func crashMessageIsRedacted() async throws {
        let c = FakeConnector(); c.toolsByServer = ["a": [spec("t")]]
        c.customize = { $0.callError = FakeFailure(description: "leak s3cret-token") }
        let m = make(c, vars: ["TOK": "s3cret-token"])
        await m.apply(try file([stdio("a", env: ["T": "${TOK}"])]))
        let r = await m.run(call("a_t"))
        #expect(r.isError && !r.text.contains("s3cret-token"))
        guard case .failed(let msg) = await m.statuses().first?.state else { Issue.record("kein failed"); return }
        #expect(!msg.contains("s3cret-token"))
    }

    @Test func plainArgsAreNotRedacted() async throws {
        let c = FakeConnector(); c.failing = ["a": "start dlx-paket fehlgeschlagen"]
        let m = make(c)
        let cfg = MCPServerConfig(name: "a", transport: .stdio(command: "pnpm", args: ["dlx-paket"], env: [:]))
        await m.apply(try file([cfg]))
        #expect(await m.statuses().first?.state == .failed("start dlx-paket fehlgeschlagen"))
    }

    @Test func collidingNamesGetStableSuffix() async throws {
        let c = FakeConnector()
        c.toolsByServer = ["a_b": [spec("c")], "a": [spec("b_c")]]
        let m = make(c)
        await m.apply(try file([stdio("a_b"), stdio("a")]))
        let names = await m.specs().map(\.name)
        #expect(Set(names).count == 2 && names.contains("a_b_c"))
        for n in names {
            let o = await m.originalName(of: n)!
            #expect((o.server, o.tool) == ("a", "b_c") || (o.server, o.tool) == ("a_b", "c"))
        }
        let again = make(c)
        await again.apply(try file([stdio("a_b"), stdio("a")]))
        #expect(await again.specs().map(\.name) == names)
        #expect(names.allSatisfy { $0.count <= 64 })
    }

    @Test func rotatedSecretRestarts() async throws {
        let box = SecretBox("v1")
        let c = FakeConnector(); c.toolsByServer = ["a": [spec("t")]]
        let m = MCPManager(connector: c, resolver: .init(lookups: [{ _ in box.value }]), environment: [:])
        let f = try file([stdio("a", env: ["T": "${TOK}"])])
        await m.apply(f); await m.apply(f)
        #expect(c.count("a") == 1)
        box.value = "v2"
        await m.apply(f)
        #expect(c.count("a") == 2 && c.sessions("a")[0].closed)
    }

    @Test func serversStartInParallel() async throws {
        let c = FakeConnector(); c.toolsByServer = ["a": [spec("t")], "b": [spec("t")]]
        let g = Gate(); c.hold("a", g); c.hold("b", g)
        let m = make(c)
        let t = Task { await m.apply(try! file([stdio("a"), stdio("b")])) }
        await g.untilWaiting(2)
        #expect(g.waiting == 2)
        g.open(); await t.value
        #expect(await m.activeToolCount == 2)
    }

    // MARK: Review Runde 2

    @Test func applyDuringCloseOfReplacedSessionKeepsNewestConfig() async throws {
        let c = FakeConnector(); c.toolsByServer = ["a": [spec("t")]]
        let g = Gate(); let first = Once()
        c.customize = { s in if first.take() { s.closeGate = g } }
        let m = make(c)
        await m.apply(try file([stdio("a", env: ["X": "1"])]))
        let t = Task { await m.apply(try! file([stdio("a", env: ["X": "2"])])) }
        await g.untilWaiting(1)                       // close der alten Sitzung hängt
        await m.apply(try file([stdio("a", env: ["X": "3"])]))
        g.open(); await t.value
        let live = c.connected.filter { !$0.1.closed }
        #expect(live.count == 1)
        if case .stdio(_, _, let env)? = live.first?.0.transport { #expect(env["X"] == "3") }
        #expect(c.sessions("a").allSatisfy { $0.closeCount <= 1 })
        #expect(await m.statuses().first?.state == .connected(toolCount: 1))
    }

    @Test func applyDuringCloseOfRemovedSessionKeepsNewEntry() async throws {
        let c = FakeConnector(); c.toolsByServer = ["a": [spec("t")]]
        let g = Gate(); let first = Once()
        c.customize = { s in if first.take() { s.closeGate = g } }
        let m = make(c)
        let f = try file([stdio("a")])
        await m.apply(f)
        let t = Task { await m.apply(.empty) }
        await g.untilWaiting(1)
        await m.apply(f)
        g.open(); await t.value
        #expect(await m.statuses().map(\.name) == ["a"])
        #expect(await m.statuses().first?.state == .connected(toolCount: 1))
        #expect(c.sessions("a").allSatisfy { $0.closeCount <= 1 })
    }

    @Test func crashCleanupDuringHeldCloseKeepsReload() async throws {
        let c = FakeConnector(); c.toolsByServer = ["a": [spec("t")]]
        let g = Gate(); let first = Once()
        c.customize = { s in if first.take() { s.callError = FakeFailure(description: "EOF"); s.closeGate = g } }
        let m = make(c)
        await m.apply(try file([stdio("a", env: ["X": "1"])]))
        let t = Task { await m.run(call("a_t")) }
        await g.untilWaiting(1)                       // Absturz-Aufräumen hängt im close
        await m.apply(try file([stdio("a")]))         // unveränderte Config, Eintrag ist schon failed -> neu verbinden
        g.open()
        let r = await t.value
        #expect(r.isError)
        #expect(await m.statuses().first?.state == .connected(toolCount: 1))
        #expect(await m.specs().map(\.name) == ["a_t"])
    }
}

private final class SecretBox: @unchecked Sendable {
    private let lock = NSLock(); private var v: String
    init(_ v: String) { self.v = v }
    var value: String { get { lock.withLock { v } } set { lock.withLock { v = newValue } } }
}

private actor Counter { var value = 0; func bump() { value += 1 } }

/// Ein festes Werkzeug `open` und stille Rückfragen, für den Executor.
private struct BuiltIn: ToolProvider {
    func specs() async -> [ToolSpec] { [spec("open")] }
    func describe(_ call: ToolCall) async -> ActionDescription { ActionDescription(kind: .openApp, summary: "x") }
    func run(_ call: ToolCall) async -> ToolResult { .ok("ok") }
}

private struct Silent: ActionAnnouncing, Confirming {
    func announce(_ action: ActionDescription) async throws {}
    func confirm(_ action: ActionDescription, reason: String) async -> ConfirmationAnswer { .yes }
}
