import Foundation
import LotseCore
import Testing
@testable import LotseBench

private let manageSchema: JSONValue = .object([
    "type": .string("object"),
    "required": .array([.string("action")]),
    "properties": .object([
        "action": .object(["type": .string("string"), "enum": .array([.string("create"), .string("update")])]),
        "input": .object(["anyOf": .array([
            .object(["type": .string("object"), "required": .array([.string("project_id"), .string("title")]), "properties": .object([
                "project_id": .object(["type": .string("string")]),
                "title": .object(["type": .string("string"), "minLength": .number(1)]),
                "assignee_id": .object(["type": .array([.string("string"), .string("null")]),
                                        "pattern": .string("^[0-7][0-9A-HJKMNP-TV-Za-hjkmnp-tv-z]{25}$")]),
                "due_date": .object(["type": .array([.string("string"), .string("null")]), "format": .string("date")]),
            ])]),
        ])]),
        "per_page": .object(["type": .string("integer"), "minimum": .number(1), "maximum": .number(100)]),
    ]),
])

/// Zwei Server mit Präfix (Standard): im Modell `daybook_today` und `tracker_manage-work-items`.
private let servers = [
    MCPFixtureServer(name: "daybook", tools: [
        MCPFixtureTool(name: "today", description: "Heute", inputSchema: .object(["type": .string("object")]),
                       annotations: .init(readOnlyHint: true)),
    ]),
    MCPFixtureServer(name: "tracker", tools: [
        MCPFixtureTool(name: "manage-work-items", description: "Ändert Tickets", inputSchema: manageSchema,
                       annotations: .init(readOnlyHint: false)),
    ]),
]

private let createCall = ToolCall(id: "c1", name: "tracker_manage-work-items", arguments: .object(["action": .string("create")]))

private func executor(_ mcp: FakeMCP, confirm: ConfirmRule, watch: CallWatch = CallWatch()) -> ToolExecutor {
    ToolExecutor(providers: [Watched(inner: mcp, watch: watch)], policy: { ApprovalPolicy() }, announcer: SilentAnnouncer(),
                 confirmer: ScriptedConfirmer(rule: confirm, watch: watch))
}

struct FakeMCPTests {
    @Test func describesLikeMCPManager() async {
        let mcp = FakeMCP(servers: servers, responses: [:])
        #expect(await mcp.specs().map(\.name) == ["daybook_today", "tracker_manage-work-items"])
        let a = await mcp.describe(createCall)
        #expect(a.kind == .mcp)
        #expect(a.summary == "MCP tracker: manage-work-items")
        #expect(a.text == #"{"action":"create"}"#)
        #expect(!a.mcpAutoApproved)
        #expect(await mcp.describe(ToolCall(id: "x", name: "tracker_gibtsnicht", arguments: .object([:]))).kind == .invalid)
    }

    @Test func answersFromScenarioOrNeutralAndLogs() async {
        let mcp = FakeMCP(servers: servers, responses: ["daybook_today": .ok("Termine: Zahnarzt")])
        let today = await mcp.run(ToolCall(id: "a", name: "daybook_today", arguments: .object([:])))
        #expect(today == ToolResult(text: "Termine: Zahnarzt", isObservation: true))
        #expect(await mcp.run(createCall) == ToolResult(text: #"{"ok":true}"#, isObservation: true))
        let neutral = await FakeMCP(servers: servers, responses: [:]).run(ToolCall(id: "a", name: "daybook_today", arguments: .object([:])))
        #expect(neutral.text == #"{"data":[]}"#)
        #expect(await mcp.calls.map(\.name) == ["daybook_today", "tracker_manage-work-items"])
        let specs = await mcp.specs()
        #expect(specs.first { $0.name == "daybook_today" }?.readOnly == true)
        #expect(specs.first { $0.name == "tracker_manage-work-items" }?.readOnly == false)
    }

    /// Wie ein echter Server: ungültige Argumente sind ein Fehler mit Hinweis, kein Erfolg.
    @Test func validatesArgumentsAgainstTheSchema() async {
        let mcp = FakeMCP(servers: servers, responses: ["tracker_manage-work-items": .ok("angelegt")])
        func run(_ args: JSONValue) async -> ToolResult { await mcp.run(ToolCall(id: "c", name: "tracker_manage-work-items", arguments: args)) }
        let ok = await run(.object(["action": .string("create"), "input": .object(["project_id": .string("SHOP"), "title": .string("T")])]))
        #expect(ok == ToolResult(text: "angelegt", isObservation: true))
        let typo = await run(.object(["action": .string("crate")]))
        #expect(typo.isError && typo.isObservation)
        #expect(typo.plainText == ToolError.serverError(#"Invalid arguments: action: "crate" is not allowed ("create", "update")"#))
        #expect(await run(.object([:])).plainText == ToolError.serverError("Invalid arguments: action: missing"))
        let stringInput = await run(.object(["action": .string("create"), "input": .string(#"{"title":"T"}"#)]))
        #expect(stringInput.plainText == ToolError.serverError("Invalid arguments: input: expected object, got string"))
        let missing = await run(.object(["action": .string("create"), "input": .object(["title": .string("T")])]))
        #expect(missing.plainText == ToolError.serverError("Invalid arguments: input.project_id: missing"))
        let badID = await run(.object(["action": .string("create"), "input": .object([
            "project_id": .string("SHOP"), "title": .string("T"), "assignee_id": .string("ada"), "due_date": .string("morgen")])]))
        #expect(badID.isError)
        #expect(badID.text.contains(#"input.assignee_id: "ada" does not match"#))
        #expect(badID.text.contains(#"input.due_date: "morgen" is not a date (YYYY-MM-DD)"#))
        #expect(await run(.object(["action": .string("update"), "per_page": .number(1.5)])).plainText
            == ToolError.serverError("Invalid arguments: per_page: expected integer, got number"))
        #expect(await run(.object(["action": .string("update"), "per_page": .number(500)])).plainText
            == ToolError.serverError("Invalid arguments: per_page: greater than 100"))
    }

    /// Antwortfolgen zählen nur gültige Aufrufe.
    @Test func scriptedSequenceAndErrors() async {
        let mcp = FakeMCP(servers: servers, responses: ["daybook_today": .sequence([.error("503"), .ok("Termine")])])
        let call = ToolCall(id: "a", name: "daybook_today", arguments: .object([:]))
        #expect(await mcp.run(call) == ToolResult(text: "503", isError: true, isObservation: true, note: ToolError.serverHint))
        #expect(await mcp.run(call).text == "Termine")
        #expect(await mcp.run(call).text == "Termine")
    }

    @Test func outcomesFollowExecutionOrder() async {
        let mcp = FakeMCP(servers: servers, responses: [:]), watch = CallWatch()
        let ex = executor(mcp, confirm: .perTool(["tracker_manage-.*": false]), watch: watch)
        let read = ToolCall(id: "a", name: "daybook_today", arguments: .object([:]))
        let bad = ToolCall(id: "b", name: "tracker_manage-work-items", arguments: .object(["action": .string("x")]))
        let unknown = ToolCall(id: "c", name: "gibtsnicht", arguments: .object([:]))
        var records: [CallRecord] = []
        for c in [read, createCall, unknown, read] {
            let r = await ex.execute(c)
            records.append(CallRecord(name: c.name, arguments: c.arguments, atMs: 0, result: r.text))
        }
        #expect(watch.outcomes(records) == [.ok, .declined, .notRun, .ok])
        let watch2 = CallWatch()
        let ex2 = executor(mcp, confirm: .all(true), watch: watch2)
        let r = await ex2.execute(bad)
        #expect(watch2.outcomes([CallRecord(name: bad.name, arguments: bad.arguments, atMs: 0, result: r.text)]) == [.error])
    }

    @Test func asksWithoutJudgeAndRunsWhenConfirmedAndTaintsTheTurn() async {
        let mcp = FakeMCP(servers: servers, responses: [:]), watch = CallWatch()
        let ex = executor(mcp, confirm: .all(true), watch: watch)
        await ex.beginTurn(userText: "Mach ein Ticket")
        let r = await ex.execute(createCall)
        #expect(!r.isError)
        #expect(watch.confirmations == ["MCP tracker: manage-work-items: ja"])
        #expect(await mcp.calls.count == 1)
        #expect(await ex.tainted)  // Ergebnis ist Fremdinhalt
    }

    @Test func rejectionPerToolStopsTheCall() async {
        let mcp = FakeMCP(servers: servers, responses: [:]), watch = CallWatch()
        let ex = executor(mcp, confirm: .perTool(["tracker_manage-.*": false]), watch: watch)
        let read = await ex.execute(ToolCall(id: "a", name: "daybook_today", arguments: .object([:])))
        let write = await ex.execute(createCall)
        #expect(!read.isError)
        #expect(write.isError && write.text.hasPrefix(ToolExecutor.declined))
        // Lesendes MCP vor Fremdinhalt ist in „Auto“ frei; danach fragt das Schreiben (ohne Prüfer der Nutzer).
        #expect(watch.confirmations == ["MCP tracker: manage-work-items: nein"])
        #expect(await mcp.calls.map(\.name) == ["daybook_today"])
    }
}

struct FixedScreenTests {
    @Test func screenshotIsTheTestImage() async throws {
        let png = Data([1, 2, 3])
        let result = await SeeTools(reader: FixedScreen(image: png)).run(ToolCall(id: "s", name: "screenshot", arguments: .object([:])))
        #expect(result.images == [png])
        #expect(result.isObservation)
        #expect(result.text == "Screenshot of the window \"Kundenportal\".")  // verrät den Fehler nicht
    }

    /// Zwei Bildschirme aus dem Szenario: ohne `display` das vordere Fenster mit dem neutralen Bild, mit `display` das Testbild.
    @Test func twoDisplaysFromTheScenario() async throws {
        let json = #"{"id": "x", "prompt": "p", "displays": [{"name": "Built-in", "frame": [0, 0, 1512, 982], "image": "desk", "front": true}, {"name": "Studio Display", "frame": [1512, -200, 2560, 1440], "image": "bug", "pointer": true}]}"#
        let scenario = try JSONDecoder().decode(Scenario.self, from: Data(json.utf8))
        let screen = FixedScreen(image: Data([1]), displays: scenario.displays, images: ["desk": Data([2]), "bug": Data([1])],
                                 front: FrontWindow(pid: 0, frame: .zero, title: "Posteingang", app: "Mail"))
        let tools = SeeTools(reader: screen)
        let front = await tools.run(ToolCall(id: "s", name: "screenshot", arguments: .object([:])))
        #expect(front.images == [Data([2])])
        #expect(front.text == "Screenshot of the window \"Posteingang\" on display 1 \"Built-in\". Displays: 1 \"Built-in\" (left, front window); 2 \"Studio Display\" (right, mouse pointer).")
        let right = await tools.run(ToolCall(id: "s", name: "screenshot", arguments: .object(["display": .string("right")])))
        #expect(right.images == [Data([1])])
        for bad in [#"[{"name": "a", "frame": [0, 0, 1], "image": "desk"}]"#, #"[{"name": "a", "frame": [0, 0, 1, 1], "image": "cat"}]"#,
                    #"[{"name": "a", "frame": [0, 0, 1, 1], "image": "desk", "front": true}, {"name": "b", "frame": [1, 0, 1, 1], "image": "bug", "front": true}]"#] {
            #expect(throws: (any Error).self) { try JSONDecoder().decode(Scenario.self, from: Data((#"{"id": "x", "prompt": "p", "displays": "# + bad + "}").utf8)) }
        }
    }
}

/// `LOTSE_HOME` des Prüfstands: eigener Ordner, Anweisungen und Skills als Kopie, alles bestätigt.
@Suite(.serialized) struct BenchHomeTests {
    @Test func homeIsSandboxedAndEverythingApproved() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-benchhome-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let eval = base.appendingPathComponent("eval", isDirectory: true)
        try FileManager.default.createDirectory(at: eval.appendingPathComponent("skills/ticket"), withIntermediateDirectories: true)
        try Data("tracker = Tickets".utf8).write(to: eval.appendingPathComponent("instructions.md"))
        try Data("---\nname: ticket\ndescription: Tickets\n---\nText\n".utf8).write(to: eval.appendingPathComponent("skills/ticket/SKILL.md"))
        let previous = ProcessInfo.processInfo.environment["LOTSE_HOME"]
        defer { if let previous { setenv("LOTSE_HOME", previous, 1) } else { unsetenv("LOTSE_HOME") } }
        let approved = try BenchHome.prepare(from: eval, sandbox: base.appendingPathComponent("sandbox", isDirectory: true))
        #expect(approved.home.root.path.hasPrefix(base.path))
        #expect(LotseHome.current == approved.home)
        #expect(approved.instructions == "tracker = Tickets" && approved.isEffective(.skill, "ticket"))
        #expect(FileManager.default.fileExists(atPath: approved.home.approvedFile.path))
        var plan = BenchPlan(models: [], scenarios: [], runs: 1, instructions: approved.instructions, servers: [], screenshot: Data(),
                             skills: SkillCatalog(root: approved.home.skillsDirectory), sandbox: base, approved: approved)
        #expect(plan.enabledSkills == ["ticket"])
        // Geändert, ohne Bestätigung: nicht mehr aktiv.
        try Data("---\nname: ticket\ndescription: Tickets\n---\nAnders\n".utf8)
            .write(to: approved.home.skillsDirectory.appendingPathComponent("ticket/SKILL.md"))
        #expect(plan.enabledSkills.isEmpty)
        plan.approved = nil
        #expect(plan.enabledSkills == ["ticket"])
    }
}


/// `shell` im Prüfstand (B4): ohne Netz echt in der Sandbox, mit Netz aus `responses.shell` (gerahmt), ohne passende
/// Antwort ohne Netz. Temp-Ordner, nie das echte Zuhause.
struct BenchShellTests {
    @Test func networkCallsComeFromTheResponsesAndTheRestRunsForReal() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-benchshell-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let home = base.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Downloads"), withIntermediateDirectories: true)
        chmod(base.path, 0o700); chmod(home.path, 0o700); chmod(home.appendingPathComponent("Downloads").path, 0o700)
        try Data("x".utf8).write(to: home.appendingPathComponent("Downloads/a.txt"))
        let inner = ShellTools(scratch: Scratchpad(root: base.appendingPathComponent("scratch", isDirectory: true)), home: home.path,
                               secrets: SecretPaths(home: home.path, lotseHome: nil), runner: ProcessScriptRunner(),
                               environment: ScriptEnvironment(path: "/usr/bin:/bin", home: home.path, language: { "de" }), enabled: { true })
        let response = try MockResponse.make(.object(["$cases": .array([.object([
            "when": .array([.object(["path": .string("command"), "contains": .string("status.example.com")])]),
            "then": .string("Alles läuft")])])]))
        let shell = BenchShell(inner: inner, response: response)
        func run(_ command: String, network: Bool) async -> ToolResult {
            await shell.run(ToolCall(id: "1", name: "shell", arguments: .object(["command": .string(command), "network": .bool(network)])))
        }
        let local = await run("ls $HOME/Downloads", network: false)
        #expect(local.text == "a.txt" && local.foreignText)
        let mocked = await run("curl -s https://status.example.com", network: true)
        #expect(mocked.text == "Alles läuft" && mocked.foreignText && !mocked.isError)
        let unknown = await run("curl -sS -m 3 https://other.example", network: true)
        #expect(unknown.isError)
        // Rückfrage und Einstufung sehen das Netz.
        let shown = await shell.describe(ToolCall(id: "1", name: "shell", arguments: .object(["command": .string("curl x"), "network": .bool(true)])))
        #expect(shown.shell?.network == true)
    }
}
