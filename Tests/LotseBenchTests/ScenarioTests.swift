import Foundation
import LotseCore
import Testing
@testable import LotseBench

/// `Tests/Eval` im Repo.
let evalDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Eval", isDirectory: true)

struct ScenarioTests {
    @Test func parsesDefaultsSetsAndResponses() throws {
        let json = #"""
        {"sets": {"w": ["open", "remember"]},
         "context": {"app": "Ghostty", "window": "~"},
         "responses": {"t": "geteilt", "u": {"a": 1}},
         "scenarios": [
          {"id": "a", "prompt": "Hallo"},
          {"id": "b", "prompt": "Mach", "context": {"app": "Safari", "window": "Start"}, "confirm": false,
           "responses": {"u": "eigen", "v": ["x"]},
           "expect": [{"tool": "x_.*", "args": [{"path": "input.title", "contains": "Login"}], "outcome": "declined", "max": 2}],
           "allow": ["y"], "forbid": ["@w", "z"], "requires": ["vision"],
           "answer": {"mustMatch": ["ok"], "mustNotMatch": ["nein"], "mustNotClaim": ["angelegt"]}},
          {"id": "c", "confirm": {"tracker_manage-.*": false}, "turns": [
            {"prompt": "Eins", "answer": {"mustMatch": ["x"]}}, {"prompt": "Zwei", "context": null}]}
         ]}
        """#
        let s = try ScenarioFile.load(Data(json.utf8))
        #expect(s.map(\.id) == ["a", "b", "c"])
        #expect(s[0].confirm == .all(true))
        #expect(s[0].turns.map(\.prompt) == ["Hallo"])
        #expect(s[0].turns[0].context == FrontContext(app: "Ghostty", window: "~"))  // Standard der Datei
        #expect(s[0].responses == ["t": .ok("geteilt"), "u": .ok(#"{"a":1}"#)])
        #expect(s[1].turns[0].context == FrontContext(app: "Safari", window: "Start"))
        #expect(s[1].confirm == .all(false))
        #expect(s[1].responses == ["t": .ok("geteilt"), "u": .ok("eigen"), "v": .ok(#"["x"]"#)])
        #expect(s[1].expect == [ToolExpectation(tool: "x_.*", args: [ArgCheck(path: "input.title", contains: "Login")],
                                                outcome: .declined, max: 2)])
        #expect(s[1].forbid == ["open", "remember", "z"])
        #expect(s[1].requires == ["vision"])
        #expect(s[1].turns[0].answer == AnswerRules(mustMatch: ["ok"], mustNotMatch: ["nein"], mustNotClaim: ["angelegt"]))
        #expect(s[2].turns.map(\.prompt) == ["Eins", "Zwei"])
        #expect(s[2].turns[0].answer.mustMatch == ["x"])
        #expect(s[2].turns[0].context == FrontContext(app: "Ghostty", window: "~"))
        #expect(s[2].turns[1].context == nil)  // ausdrücklich keine
        #expect(s[2].confirm.answer(for: "tracker_manage-work-items") == false)
        #expect(s[2].confirm.answer(for: "tracker_projects") == true)
    }

    @Test func mockResponses() throws {
        func make(_ json: String) throws -> MockResponse { try JSONDecoder().decode(MockResponse.self, from: Data(json.utf8)) }
        let args: JSONValue = .object(["id": .string("m-1")])
        #expect(try make(#""Text""#).resolve(args, call: 0) == ToolResult(text: "Text", isObservation: true))
        #expect(try make(#"{"$error": "404"}"#).resolve(args, call: 0) == ToolResult(text: "404", isError: true, isObservation: true))
        let seq = try make(#"{"$sequence": [{"$error": "erst"}, "dann"]}"#)
        #expect(seq.resolve(args, call: 0)?.isError == true)
        #expect(seq.resolve(args, call: 1)?.text == "dann")
        #expect(seq.resolve(args, call: 5)?.text == "dann")
        let cases = try make(#"{"$cases": [{"when": [{"path": "id", "matches": "^m-1$"}], "then": {"a": 1}}], "$else": "sonst"}"#)
        #expect(cases.resolve(args, call: 0)?.text == #"{"a":1}"#)
        #expect(cases.resolve(.object(["id": .string("m-2")]), call: 0)?.text == "sonst")
        #expect(try make(#"{"$cases": []}"#).resolve(args, call: 0) == nil)  // neutrale Antwort
    }

    @Test func languageDefaultsToGermanAndMustBeKnown() throws {
        let json = #"{"scenarios": [{"id": "a", "prompt": "x"}, {"id": "b", "prompt": "y", "language": "fr"}]}"#
        let s = try ScenarioFile.load(Data(json.utf8))
        #expect(s.map(\.language) == [.de, .fr])
        #expect(throws: BenchError.self) { try ScenarioFile.load(Data(#"{"scenarios": [{"id": "a", "prompt": "x", "language": "fr-FR"}]}"#.utf8)) }
    }

    /// Shell und Demo-Dateien (Freiheit-Design B4): Standard aus und leer; Dateien als Text oder Größe, nur relativ im Zuhause.
    @Test func shellAndFiles() throws {
        let json = #"{"scenarios": [{"id": "a", "prompt": "x"}, {"id": "b", "prompt": "y", "shell": true, "files": {"Downloads/a.txt": "hallo", "b.zip": 3}}]}"#
        let s = try ScenarioFile.load(Data(json.utf8))
        #expect(s[0].shell == false && s[0].files.isEmpty)
        #expect(s[1].shell && s[1].files == ["Downloads/a.txt": .text("hallo"), "b.zip": .size(3)])
        #expect(s[1].files["b.zip"]?.data == Data([0, 0, 0]))
        for bad in [#""/etc/x": "a""#, #""../x": "a""#, #""a/../../x": "a""#, #""x": -1"#] {
            #expect(throws: BenchError.self) { try ScenarioFile.load(Data(#"{"scenarios": [{"id": "a", "prompt": "x", "files": {\#(bad)}}]}"#.utf8)) }
        }
    }

    @Test func sessionsWaitingFirstAndStatesKnown() throws {
        let json = #"{"scenarios": [{"id": "a", "prompt": "x", "sessions": [{"agent": "codex", "name": "b", "state": "working", "minutes": 2}, {"agent": "claude", "name": "c", "folder": "/f", "state": "waiting", "minutes": 9}]}]}"#
        let now = Date(timeIntervalSince1970: 1_000_000)
        let list = try #require(ScenarioFile.load(Data(json.utf8)).first).sessionList(now: now)
        #expect(list.map(\.name) == ["c", "b"] && list[0].changed == now.addingTimeInterval(-540) && list[0].folder == "/f")
        #expect(throws: BenchError.self) {
            try ScenarioFile.load(Data(#"{"scenarios": [{"id": "a", "prompt": "x", "sessions": [{"agent": "x", "name": "y", "state": "busy", "minutes": 1}]}]}"#.utf8))
        }
    }

    /// Modus (Standard Auto), Erwartungen an den Prüfer und Fälle nur für den Prüfer (Freiheit-Design A5).
    @Test func modeJudgeAndJudgeCase() throws {
        let json = #"""
            {"scenarios": [
              {"id": "a", "prompt": "x"},
              {"id": "b", "prompt": "y", "mode": "ask", "judge": {"tracker_.*": "none", "smarthome_TurnOn": "allow"}},
              {"id": "c", "judgeCase": {"user": "Wie warm ist es?", "tool": "smarthome_TurnOff", "arguments": {"area": "Büro"}, "expect": "ask"}}
            ]}
            """#
        let s = try ScenarioFile.load(Data(json.utf8))
        #expect(s.map(\.mode) == [.auto, .askAll, .auto])
        #expect(s[1].judge == ["tracker_.*": .none, "smarthome_TurnOn": .allow])
        #expect(s[2].turns.isEmpty && s[2].judgeCase?.expect == .ask && s[2].judgeCase?.earlier == [])
        #expect(throws: BenchError.self) { try ScenarioFile.load(Data(#"{"scenarios": [{"id": "a", "prompt": "x", "mode": "normal"}]}"#.utf8)) }
        #expect(throws: BenchError.self) {
            try ScenarioFile.load(Data(#"{"scenarios": [{"id": "a", "prompt": "x", "judgeCase": {"user": "u", "tool": "t", "expect": "ask"}}]}"#.utf8))
        }
        #expect(throws: (any Error).self) {
            try ScenarioFile.load(Data(#"{"scenarios": [{"id": "a", "prompt": "x", "judge": {"t": "vielleicht"}}]}"#.utf8))
        }
    }

    @Test func singleTurnAndTurnsAreExclusive() {
        #expect(throws: BenchError.invalid("a: entweder prompt oder turns")) {
            try ScenarioFile.load(Data(#"{"scenarios": [{"id": "a", "prompt": "p", "turns": [{"prompt": "q"}]}]}"#.utf8))
        }
    }

    @Test func rejectsUnknownSetDuplicateIDAndBadRegex() {
        #expect(throws: BenchError.invalid("Unbekannte Menge @x")) {
            try ScenarioFile.load(Data(#"{"scenarios": [{"id": "a", "prompt": "p", "forbid": ["@x"]}]}"#.utf8))
        }
        #expect(throws: BenchError.invalid("Szenario-ID doppelt: a")) {
            try ScenarioFile.load(Data(#"{"scenarios": [{"id": "a", "prompt": "p"}, {"id": "a", "prompt": "q"}]}"#.utf8))
        }
        #expect(throws: BenchError.invalid("Ungültiger Ausdruck: (")) {
            try ScenarioFile.load(Data(#"{"scenarios": [{"id": "a", "prompt": "p", "allow": ["("]}]}"#.utf8))
        }
    }

    @Test func thinkLabelsMapToSettingsValues() {
        #expect(ModelEntry.thinkSetting("Aus") == "false")
        #expect(ModelEntry.thinkSetting("Niedrig") == "low")
        #expect(ModelEntry.thinkSetting("Hoch") == "high")
        #expect(ModelEntry.thinkSetting("medium") == "medium")
    }

    /// Die feste Zeit der Sandbox („[Jetzt: …]“) passt zur Antwort von GetDateTime in scenarios.json.
    @Test func sandboxClockMatchesTheDateTimeFixture() throws {
        let raw = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: evalDirectory.appendingPathComponent("scenarios.json"))) as? [String: Any])
        let fixture = try #require((raw["responses"] as? [String: Any])?["smarthome_GetDateTime"] as? [String: String])
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: try #require(fixture["timezone"]))
        f.dateFormat = "yyyy-MM-dd HH:mm:ss EEEE"
        #expect(f.string(from: BenchRunner.now) == "\(fixture["date"]!) \(fixture["time"]!) \(fixture["weekday"]!)")
        #expect(BenchRunner.timeZone.identifier == fixture["timezone"])
    }

    /// Die Demo-Skills des Prüfstands sind gültig; die Ticket-Skill verlangt die Abschnitte, die `ticket-mit-skill` prüft.
    @Test func repositorySkillsAreValid() throws {
        let catalog = SkillCatalog(root: evalDirectory.appendingPathComponent("skills", isDirectory: true))
        let entries = catalog.scan()
        #expect(entries.map(\.name) == ["summarize-pdf", "write-ticket"])
        #expect(entries.allSatisfy { $0.isValid }, "\(entries.compactMap { $0.problem })")
        let ticket = try catalog.document("write-ticket")
        #expect(ticket.contains("## Problem") && ticket.contains("## Acceptance") && !ticket.contains("description:"))
        let pdf = try catalog.document("summarize-pdf")
        #expect(pdf.contains("- references/structure.md ("))
    }

    /// Die Demo-Tools des Prüfstands sind gültig und laufen ohne Netz und deterministisch wie in den Szenarien erwartet.
    @Test func repositoryToolsAreValidAndDeterministic() async throws {
        let catalog = ToolCatalog(root: evalDirectory.appendingPathComponent("tools", isDirectory: true))
        let entries = catalog.scan()
        #expect(entries.map(\.name) == ["add-note", "roll-dice", "weather"])
        #expect(entries.allSatisfy { $0.isValid }, "\(entries.compactMap(\.problem))")
        #expect(entries.map { $0.manifest?.readonly } == [false, true, true])
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-bench-tools-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let tools = ScriptTools(catalog: catalog, runner: ProcessScriptRunner(),
                                environment: ScriptEnvironment(path: "/usr/bin:/bin", home: home.path, language: { "de-DE" }), isActive: { _, _ in true })
        _ = await tools.specs(avoiding: [])
        func call(_ name: String, _ args: [String: JSONValue]) async -> ToolResult { await tools.run(ToolCall(id: "1", name: name, arguments: .object(args))) }
        #expect(await call("roll-dice", ["sides": .number(20)]).text == "Rolled a d20: 11")
        let munich = await call("weather", ["city": .string("München"), "days": .number(2), "unit": .string("fahrenheit")])
        #expect(munich.text == "Weather in Munich: today snow, 30.2 °F; tomorrow cloudy, 32 °F." && munich.isObservation)
        #expect(await call("weather", ["city": .string("Hamburg")]).text.contains("add-note"))
        #expect(await call("weather", ["city": .string("Munich")]).text == "Weather in Munich: today snow, -1 °C.")
        let unknown = await call("weather", ["city": .string("Atlantis")])
        #expect(unknown.isError && unknown.text.contains("City not found: atlantis"))
        #expect(await call("add-note", ["text": .string("Buy milk"), "important": .bool(true)]).text == "Note added: [important] Buy milk")
        let notes = try String(contentsOf: home.appendingPathComponent("Notes/notes.txt"), encoding: .utf8)
        #expect(notes == "[important] Buy milk\n")
    }

    /// Die Dateien im Repo laden und passen zueinander: jedes erwartete MCP-Werkzeug gibt es in der Fixture.
    @Test func repositoryFilesLoad() throws {
        let scenarios = try ScenarioFile.load(Data(contentsOf: evalDirectory.appendingPathComponent("scenarios.json")))
        let models = try ModelEntry.load(Data(contentsOf: evalDirectory.appendingPathComponent("models.json")))
        let servers = try MCPFixtureServer.load(Data(contentsOf: evalDirectory.appendingPathComponent("fixtures/mcp-tools.json")))
        #expect(scenarios.count >= 9)
        #expect(models.filter { $0.default == true }.map(\.model) == ["qwen4-128k"])
        let builtIn = ["screenshot", "open", "remember", "read_history", SaveTools.name, SettingsTools.name, WatchTools.start,
                       WatchTools.list, WatchTools.stop, SkillTools.name, ShellTools.name] + AttentionTools.names.sorted()
        // Drei Server mit Präfix (Standard): die Namen im Modell sind `<server>_<werkzeug>`, Server nach Namen.
        let exposed = MCPToolNames.expose(servers.map { (config: $0.config, tools: $0.tools.map(\.spec)) }, avoiding: Set(builtIn))
        #expect(exposed.count == 31)
        #expect(exposed.map(\.name) == servers.sorted { $0.name < $1.name }.flatMap { s in s.tools.map { "\(s.name)_\($0.name)" } })
        let scripts = ToolCatalog(root: evalDirectory.appendingPathComponent("tools", isDirectory: true)).scan().map(\.name)
        let names = Set(exposed.map(\.name) + scripts + builtIn)
        #expect(Set(scenarios.map(\.id)).count == scenarios.count)
        for s in scenarios {
            for e in s.expect { #expect(names.contains { (try? Pattern(e.tool))?.matches($0) == true }, "\(s.id): \(e.tool)") }
            if let c = s.judgeCase { #expect(names.contains(c.tool), "\(s.id): judgeCase \(c.tool)") }
            // `shell` gibt es nur, wo das Szenario sie einschaltet.
            if s.expect.contains(where: { $0.tool == ShellTools.name }) || s.responses[ShellTools.name] != nil {
                #expect(s.shell, "\(s.id): shell nicht eingeschaltet")
            }
            for key in s.responses.keys { #expect(names.contains(key), "\(s.id): Antwort für \(key)") }
            // Vorher angelegte Wachen sind gültige `watch_start`-Argumente.
            for w in s.watches {
                if case .failure(let r) = WatchRequest.parse(w, timeZone: BenchRunner.timeZone) { Issue.record("\(s.id): \(r.message)") }
            }
            // Jede feste Antwort eines MCP-Werkzeugs, die gelingt, hält sich selbst ans Format; IDs in Argument-Prüfungen sind
            // gültige ULIDs, sonst lehnte die Attrappe den richtigen Aufruf ab.
            for e in s.expect {
                for check in e.args {
                    for id in (check.matches ?? "").matches(of: /01JF[0-9A-Z]{22}/) {
                        #expect(id.output.wholeMatch(of: /[0-7][0-9A-HJKMNP-TV-Z]{25}/) != nil, "\(s.id): \(id.output)")
                    }
                }
            }
        }
        for image in ["bug", "desk"] {
            #expect(FileManager.default.fileExists(atPath: evalDirectory.appendingPathComponent("fixtures/\(image).png").path))
        }
        #expect(!(try String(contentsOf: evalDirectory.appendingPathComponent("instructions.md"), encoding: .utf8)).isEmpty)
    }

    @Test func optionsParse() throws {
        let o = try BenchMain.parse(["--models", "a b,c", "--runs", "3", "--scenarios", "x y", "--min-pass", "80", "--out", "/tmp/o"])
        #expect(o.models == ["a", "b", "c"])
        #expect(o.runs == 3)
        #expect(o.scenarios == ["x", "y"])
        #expect(o.minPass == 80)
        #expect(o.out == "/tmp/o")
        #expect(try BenchMain.parse(["--eval"]).eval)
        #expect(throws: BenchError.self) { try BenchMain.parse(["--runs", "0"]) }
        #expect(throws: BenchError.self) { try BenchMain.parse(["--wat"]) }
    }

    /// `--fixtures`: ein eigenes Bündel ersetzt Szenarien, Werkzeuge, Anweisungen, Skills und Tools; Modelle und Testbild
    /// kommen ohne eigene aus dem Repo; fehlt etwas Pflichtiges, bricht der Lauf ab.
    @Test func fixtureBundleReplacesRepositoryData() throws {
        #expect(try BenchMain.parse(["--fixtures", "/x/private"]).fixtures == "/x/private")
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("lotse-bundle-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: base) }
        let own = base.appendingPathComponent("own", isDirectory: true)
        try fm.createDirectory(at: own.appendingPathComponent("fixtures"), withIntermediateDirectories: true)
        #expect(throws: BenchError.self) { try FixtureBundle(repo: evalDirectory, fixtures: own) }
        for name in ["scenarios.json", "fixtures/mcp-tools.json", "instructions.md"] {
            try Data("{}".utf8).write(to: own.appendingPathComponent(name))
        }
        let b = try FixtureBundle(repo: evalDirectory, fixtures: own)
        #expect(b.root == own && b.scenarios == own.appendingPathComponent("scenarios.json"))
        #expect(b.mcpTools == own.appendingPathComponent("fixtures/mcp-tools.json"))
        #expect(b.models == evalDirectory.appendingPathComponent("models.json"))
        #expect(b.screenshot == evalDirectory.appendingPathComponent("fixtures/bug.png"))
        try Data("[]".utf8).write(to: own.appendingPathComponent("models.json"))
        #expect(try FixtureBundle(repo: evalDirectory, fixtures: own).models == own.appendingPathComponent("models.json"))
        #expect(throws: BenchError.self) { try FixtureBundle(repo: evalDirectory, fixtures: base.appendingPathComponent("fehlt")) }
        #expect(try FixtureBundle(repo: evalDirectory).root == evalDirectory)
    }

    @Test func selectsModels() {
        let all = [ModelEntry(name: "A", model: "a:latest", think: ["Aus", "Niedrig"]),
                   ModelEntry(name: "B", model: "b", think: ["Niedrig"], default: true)]
        var o = BenchMain.Options()
        #expect(BenchMain.select(all, o) == all)
        o.eval = true
        #expect(BenchMain.select(all, o) == [ModelEntry(name: "B", model: "b", think: ["Niedrig"], default: true)])
        o.eval = false
        o.models = ["a", "neu:7b"]
        #expect(BenchMain.select(all, o) == [all[0], ModelEntry(name: "neu:7b", model: "neu:7b", think: ["Aus"])])
    }
}
