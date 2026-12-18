import Foundation
import Testing
@testable import LotseCore

/// Kopf einer TOOL.md: Felder, `args` als kleine YAML-Teilmenge, ungültig mit Grund.
@Suite struct ToolManifestTests {
    func parse(_ head: String, folder: String = "wetter") throws -> ToolManifest {
        try ToolManifest.parse("---\n\(head)\n---\nText für Menschen.\n", folder: folder)
    }

    func problem(_ head: String, folder: String = "wetter") -> String? {
        do { _ = try parse(head, folder: folder); return nil } catch { return (error as? ToolManifest.Problem)?.message ?? "\(error)" }
    }

    /// Das Beispiel aus dem Design, Inline-Abbildungen mit Kommentaren.
    @Test func specExample() throws {
        let m = try parse("""
            name: wetter                      # = Ordnername
            description: Aktuelles Wetter für einen Ort. Nutze es bei Fragen nach Wetter oder Temperatur.
            args:
              ort: {type: string, description: Stadt oder Ort, required: true}
              tage: {type: integer, description: Vorhersage in Tagen, default: 1, minimum: 1, maximum: 7}
            confirm: ask                      # ask (Standard) | announce | never
            timeout: 20                       # Sekunden, Standard 30, max 300
            run: run.sh                       # optional, Standard run.sh
            """)
        #expect(m.name == "wetter" && m.confirm == .ask && m.timeout == 20 && m.run == "run.sh" && !m.readonly)
        #expect(m.description == "Aktuelles Wetter für einen Ort. Nutze es bei Fragen nach Wetter oder Temperatur.")
        #expect(m.arguments == [
            ToolArgument(name: "ort", kind: .string, description: "Stadt oder Ort", required: true),
            ToolArgument(name: "tage", kind: .integer, description: "Vorhersage in Tagen", defaultValue: .number(1), minimum: 1, maximum: 7),
        ])
    }

    @Test func defaults() throws {
        let m = try parse("name: wetter\ndescription: D")
        #expect(m.confirm == .ask && m.timeout == 30 && m.run == "run.sh" && !m.readonly && m.arguments.isEmpty)
        #expect(try parse("name: wetter\ndescription: D\nargs: {}").arguments.isEmpty)
    }

    /// Eingerückte Blöcke, alle Typen, Listen inline und als `- `-Zeilen, Anführungszeichen.
    @Test func blockFormAllTypes() throws {
        let m = try parse("""
            name: wetter
            description: "Wetter: heute, morgen"
            confirm: never
            readonly: true
            args:
              einheit:
                type: enum
                values: [celsius, fahrenheit]
                default: celsius
              modus:
                type: enum
                description: Wie genau
                values:
                  - kurz
                  - "lang, ausführlich"
              laut:
                type: boolean
                default: false
              faktor:
                type: number   # Kommentar
                minimum: 0.5
                maximum: 2.5
              notiz:
                type: string
                description: Text, auch mit Kommas: geht im Block
                default: "1"
            """)
        #expect(m.description == "Wetter: heute, morgen" && m.confirm == .never && m.readonly)
        #expect(m.arguments.map(\.name) == ["einheit", "modus", "laut", "faktor", "notiz"])
        #expect(m.arguments[0].kind == .enumeration(["celsius", "fahrenheit"]) && m.arguments[0].defaultValue == .string("celsius"))
        #expect(m.arguments[1].kind == .enumeration(["kurz", "lang, ausführlich"]) && m.arguments[1].description == "Wie genau")
        #expect(m.arguments[2].kind == .boolean && m.arguments[2].defaultValue == .bool(false))
        #expect(m.arguments[3].kind == .number && m.arguments[3].minimum == 0.5 && m.arguments[3].maximum == 2.5)
        #expect(m.arguments[4].description == "Text, auch mit Kommas: geht im Block" && m.arguments[4].defaultValue == .string("1"))
    }

    @Test func inlineArgsMapAndQuotedValues() throws {
        let m = try parse("name: wetter\ndescription: D\nargs: {ort: {type: string, description: \"Stadt, Ort\"}, n: {type: integer}}")
        #expect(m.arguments.map(\.name) == ["ort", "n"] && m.arguments[0].description == "Stadt, Ort")
    }

    @Test func fileType() throws {
    let m = try parse("name: wetter\ndescription: D\nargs:\n  datei: {type: file}")
    #expect(m.arguments.first?.kind == ToolArgument.Kind.file && m.arguments.first?.kind.title == L("Datei"))
}

@Test func invalidHeads() {
        #expect(problem("name: anders\ndescription: D") == "name „anders“ passt nicht zum Ordnernamen")
        #expect(problem("description: D") == "name fehlt im Kopf")
        #expect(problem("name: wetter") == "description fehlt im Kopf")
        #expect(problem("name: wetter\ndescription: D\nconfirm: immer") == "confirm „immer“ unbekannt (ask, announce oder never)")
        #expect(problem("name: wetter\ndescription: D\ntimeout: 301")?.hasPrefix("timeout muss") == true)
        #expect(problem("name: wetter\ndescription: D\ntimeout: 0")?.hasPrefix("timeout muss") == true)
        #expect(problem("name: wetter\ndescription: D\nrun: ../x.sh")?.hasPrefix("run muss") == true)
        #expect(problem("name: wetter\ndescription: D\nrun: /bin/sh")?.hasPrefix("run muss") == true)
        #expect(problem("name: wetter\ndescription: D\nreadonly: ja") == "readonly muss true oder false sein")
        #expect(problem("name: wetter\ndescription: D\nconfirms: never") == "Unbekanntes Feld „confirms“ im Kopf")
        #expect(problem("name: wetter\nname: wetter\ndescription: D") == "Feld „name“ doppelt")
        #expect(problem("name: wetter\ndescription: \(String(repeating: "x", count: 1025))")?.hasPrefix("description zu lang") == true)
    }

    @Test func invalidArguments() {
        func args(_ block: String) -> String? { problem("name: wetter\ndescription: D\nargs:\n" + block) }
        #expect(args("  ort: {type: text}") == "Argument „ort“: type „text“ unbekannt (string, integer, number, boolean, enum, file)")
        #expect(args("  ort: {description: x}") == "Argument „ort“: type fehlt")
        #expect(args("  ort: {type: string, pflicht: true}") == "Argument „ort“: unbekannter Schlüssel „pflicht“")
        #expect(args("  e: {type: enum}") == "Argument „e“: enum braucht values: [a, b]")
        #expect(args("  e: {type: enum, values: []}") == "Argument „e“: values ist leer")
        #expect(args("  e: {type: enum, values: [a, a]}") == "Argument „e“: Wert „a“ doppelt")
        #expect(args("  s: {type: string, values: [a]}") == "Argument „s“: values gibt es nur bei type: enum")
        #expect(args("  n: {type: integer, default: zwei}")?.hasPrefix("Argument „n“: default „zwei“ passt nicht") == true)
        #expect(args("  n: {type: integer, default: 9, maximum: 5}")?.contains("und den Grenzen") == true)
        #expect(args("  n: {type: integer, minimum: 5, maximum: 1}") == "Argument „n“: minimum größer als maximum")
        #expect(args("  n: {type: integer, minimum: 1.5}") == "Argument „n“: minimum/maximum müssen ganze Zahlen sein")
        #expect(args("  s: {type: string, minimum: 1}") == "Argument „s“: minimum/maximum nur bei integer oder number")
        #expect(args("  b: {type: boolean, default: \"true\"}")?.hasPrefix("Argument „b“: default") == true)
        #expect(args("  s: {type: string, required: ja}") == "Argument „s“: required muss true oder false sein")
        #expect(args("  s: {type: string, required: true, default: x}") == "Argument „s“: required und default zusammen ergeben keinen Sinn")
        // Komma in einem einfachen Wert einer Inline-Abbildung: wie in YAML ungültig, mit Hinweis.
        #expect(args("  ort: {type: string, description: Stadt, oder Ort}")?.contains("Kommas in Werten in Anführungszeichen") == true)
        #expect(args("  Ort: {type: string}")?.hasPrefix("Argumentname „Ort“ ungültig") == true)
        #expect(args("  a-b: {type: string}\n  a_b: {type: string}")?.contains("LOTSE_ARG_A_B") == true)
        #expect(args("  ort: {type: string}\n  ort: {type: string}") == "args: „ort“ doppelt")
        #expect(args("\tort: {type: string}")?.contains("Tabulator") == true)
        #expect(args("  ort:\n\t type: string")?.contains("Tabulator") == true)
        #expect(args("  ort:\n    type: string\n   description: x")?.contains("Einrückung") == true)
        #expect(args("  ort: {type: string")?.contains("„}“ fehlt") == true)
        #expect(args("  ort: {type: string, description: \"offen}")?.contains("nicht geschlossen") == true)
        #expect(args("  ort: &a {type: string}")?.contains("Anker") == true)
        #expect(args("  ort:\n    type: string\n    description: |\n      Text")?.contains("Blockwerte") == true)
        #expect(args("  ort: [a, b]") == "Argument „ort“: erwartet {type: …, description: …}")
        #expect(problem("name: wetter\ndescription: D\nargs: [a]") == "args muss eine Abbildung sein (Name: {…})")
    }

    @Test func schemaForModel() throws {
        let m = try parse("""
            name: wetter
            description: D
            args:
              ort: {type: string, description: Stadt, required: true}
              tage: {type: integer, default: 1, minimum: 1, maximum: 7}
              einheit: {type: enum, values: [celsius, fahrenheit], default: celsius}
              laut: {type: boolean}
              faktor: {type: number}
            """)
        let s = m.schema
        #expect(s["type"] == .string("object") && s["additionalProperties"] == .bool(false))
        #expect(s["required"] == .array([.string("ort")]))
        let p = try #require(s["properties"]?.objectValue)
        #expect(p["ort"] == .object(["type": .string("string"), "description": .string("Stadt")]))
        #expect(p["tage"] == .object(["type": .string("integer"), "default": .number(1), "minimum": .number(1), "maximum": .number(7)]))
        #expect(p["einheit"] == .object(["type": .string("string"), "enum": .array([.string("celsius"), .string("fahrenheit")]),
                                         "default": .string("celsius")]))
        #expect(p["laut"] == .object(["type": .string("boolean")]) && p["faktor"] == .object(["type": .string("number")]))
    }

    @Test func resolveArguments() throws {
        let m = try parse("""
            name: wetter
            description: D
            args:
              ort: {type: string, required: true}
              tage: {type: integer, default: 1, minimum: 1, maximum: 7}
              einheit: {type: enum, values: [celsius, fahrenheit]}
              laut: {type: boolean}
              faktor: {type: number, minimum: 0}
            """)
        func ok(_ raw: Any) throws -> [String] {
            switch m.resolve(J(raw)) {
            case .success(let r): return r.map { "\($0.argument.name)=\($0.text)" }
            case .failure(let f): Issue.record("\(f.message)"); return []
            }
        }
        func fail(_ raw: Any) -> String? {
            if case .failure(let f) = m.resolve(J(raw)) { return f.message }
            return nil
        }
        #expect(try ok(["ort": "Berlin"]) == ["ort=Berlin", "tage=1"])
        #expect(try ok(["ort": "Berlin", "tage": 3, "einheit": "fahrenheit", "laut": true, "faktor": 2.5])
            == ["ort=Berlin", "tage=3", "einheit=fahrenheit", "laut=true", "faktor=2.5"])
        #expect(try ok(["ort": "Berlin", "tage": NSNull(), "laut": false]) == ["ort=Berlin", "tage=1", "laut=false"])
        // Was falsch war (Feld, erwartet, bekommen) und was zu tun ist; alle Probleme auf einmal.
        let missing = "Invalid arguments for wetter: ort is missing (required). Fill in the missing values (from another tool's result or by asking the user; do not invent them) and call wetter again."
        func wrong(_ problems: String) -> String { "Invalid arguments for wetter: \(problems). Correct the arguments and call wetter again." }
        #expect(fail([String: Any]()) == missing)
        #expect(fail(NSNull()) == missing)
        #expect(fail(["ort": 5]) == wrong("ort must be text (got number 5)"))
        #expect(fail(["ort": "B", "tage": "3"]) == wrong(#"tage must be an integer from 1 to 7 (got string "3")"#))
        #expect(fail(["ort": "B", "tage": 2.5]) == wrong("tage must be an integer from 1 to 7 (got number 2.5)"))
        #expect(fail(["ort": "B", "tage": 8]) == wrong("tage must be an integer from 1 to 7 (got number 8)"))
        #expect(fail(["ort": "B", "tage": 0]) == wrong("tage must be an integer from 1 to 7 (got number 0)"))
        #expect(fail(["ort": "B", "faktor": -0.5]) == wrong("faktor must be a number of at least 0 (got number -0.5)"))
        #expect(fail(["ort": "B", "einheit": "kelvin"]) == wrong(#"einheit must be one of celsius, fahrenheit (got string "kelvin")"#))
        #expect(fail(["ort": "B", "laut": "ja"]) == wrong(#"laut must be true or false (got string "ja")"#))
        #expect(fail(["ort": "B", "wind": true, "regen": 1])
            == wrong("regen is not a parameter of this tool (allowed: ort, tage, einheit, laut, faktor); wind is not a parameter of this tool (allowed: ort, tage, einheit, laut, faktor)"))
        #expect(fail(["ort": "a\u{0}b"]) == wrong("ort contains a null character"))
        #expect(fail(["ort": String(repeating: "x", count: 4097)])?.contains("too long") == true)
        #expect(fail([Any]()) == wrong("arguments must be a JSON object (got an array)"))
        #expect(fail(["tage": "x", "einheit": "k"]) == "Invalid arguments for wetter: ort is missing (required); tage must be an integer from 1 to 7 (got string \"x\"); einheit must be one of celsius, fahrenheit (got string \"k\"). Fill in the missing values (from another tool's result or by asking the user; do not invent them) and call wetter again."
        )
    }

    @Test func environmentNames() {
        #expect(ToolArgument(name: "max-tage", kind: .integer).environmentName == "LOTSE_ARG_MAX_TAGE")
        #expect(ToolArgument(name: "ort_2", kind: .string).environmentName == "LOTSE_ARG_ORT_2")
    }
}

/// Fixture-Verzeichnis für Tool-Katalog und Ausführung; immer im Temp-Ordner.
struct ToolDir {
    let base: URL
    let root: URL
    var catalog: ToolCatalog { ToolCatalog(root: root) }

    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-tools-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("tools", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    /// Tool mit TOOL.md (Kopf ohne `---`) und Skript.
    @discardableResult
    func tool(_ folder: String, head: String? = nil, script: String = "#!/bin/sh\necho ok\n", executable: Bool = true,
              scriptName: String = "run.sh") throws -> URL {
        let d = root.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try Data("---\n\(head ?? "name: \(folder)\ndescription: Test-Tool \(folder).")\n---\n".utf8).write(to: d.appendingPathComponent("TOOL.md"))
        let s = d.appendingPathComponent(scriptName)
        try Data(script.utf8).write(to: s)
        chmod(s.path, executable ? 0o755 : 0o644)
        return d
    }
}

@Suite struct ToolCatalogTests {
    @Test func validAndInvalidFolders() throws {
        let t = try ToolDir()
        try t.tool("gut")
        try t.tool("nicht-ausfuehrbar", executable: false)
        try t.tool("ohne-skript", head: "name: ohne-skript\ndescription: D\nrun: fehlt.sh")
        try t.tool("Falsch")
        try t.tool("anders", head: "name: x\ndescription: D")
        try FileManager.default.createDirectory(at: t.root.appendingPathComponent("leer"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: t.root.appendingPathComponent("datei.txt"))
        let entries = Dictionary(uniqueKeysWithValues: t.catalog.scan().map { ($0.name, $0) })
        #expect(entries.keys.sorted() == ["Falsch", "anders", "gut", "leer", "nicht-ausfuehrbar", "ohne-skript"])
        #expect(entries["gut"]?.isValid == true && entries["gut"]?.description == "Test-Tool gut.")
        #expect(entries["nicht-ausfuehrbar"]?.problem == "Skript „run.sh“ ist nicht ausführbar (chmod +x run.sh)")
        #expect(entries["nicht-ausfuehrbar"]?.manifest != nil)
        #expect(entries["ohne-skript"]?.problem == "Skript „fehlt.sh“ fehlt")
        #expect(entries["Falsch"]?.problem?.hasPrefix("Ordnername ungültig") == true)
        #expect(entries["anders"]?.problem == "name „x“ passt nicht zum Ordnernamen")
        #expect(entries["leer"]?.problem == "TOOL.md fehlt")
    }

    @Test func scriptMustStayInsideAndHaveOneName() throws {
        let t = try ToolDir()
        let outside = t.base.appendingPathComponent("draussen.sh")
        try Data("#!/bin/sh\necho x\n".utf8).write(to: outside)
        chmod(outside.path, 0o755)
        let d = try t.tool("link", head: "name: link\ndescription: D\nrun: los.sh")
        try FileManager.default.createSymbolicLink(at: d.appendingPathComponent("los.sh"), withDestinationURL: outside)
        let h = try t.tool("hard", head: "name: hard\ndescription: D\nrun: los.sh")
        #expect(link(outside.path, h.appendingPathComponent("los.sh").path) == 0)
        let inner = try t.tool("innen", head: "name: innen\ndescription: D\nrun: bin/los")
        try FileManager.default.createDirectory(at: inner.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: inner.appendingPathComponent("bin/los"), withDestinationURL: inner.appendingPathComponent("run.sh"))
        #expect(t.catalog.entry(folder: "link")?.problem == "Skript „los.sh“ liegt außerhalb des Tool-Ordners")
        #expect(t.catalog.entry(folder: "hard")?.problem == "Skript „los.sh“ ist ein Hardlink")
        #expect(t.catalog.entry(folder: "innen")?.isValid == true)
    }

    @Test func linkedToolFolderIsAllowed() throws {
        let t = try ToolDir()
        let elsewhere = try ToolDir(base: t.base.appendingPathComponent("extern"))
        try elsewhere.tool("geteilt")
        try FileManager.default.createSymbolicLink(at: t.root.appendingPathComponent("geteilt"), withDestinationURL: elsewhere.root.appendingPathComponent("geteilt"))
        let e = try #require(t.catalog.entry(folder: "geteilt"))
        #expect(e.isValid && e.linkTarget != nil)
    }

    @Test func templateIsAValidToolAndNeverOverwrites() throws {
        let t = try ToolDir()
        let first = try t.catalog.createTemplate()
        let second = try t.catalog.createTemplate()
        #expect(first.lastPathComponent == "roll-dice" && second.lastPathComponent == "roll-dice-2")
        let e = try #require(t.catalog.entry(folder: "roll-dice-2"))
        #expect(e.isValid, "\(e.problem ?? "")")
        #expect(e.manifest?.arguments.first?.name == "sides" && e.manifest?.readonly == true && e.manifest?.timeout == 10)
        let result = ProcessScriptRunner.execute(
            ScriptRequest(executable: second.appendingPathComponent("run.sh").path, directory: second.path, arguments: [],
                          environment: ["PATH": "/usr/bin:/bin", "LOTSE_ARG_SIDES": "20"], timeout: .seconds(5)), cancelled: { false })
        let out = try result.get()
        #expect(out.status == .exited(0) && out.stdout.hasPrefix("Rolled: ") && out.stdout.contains("20 sides"))
    }

    /// Gesamt-Review I2: „Neues Tool…“ schreibt nie in einen verknüpften `tools/`-Bereich und nie über eine Verknüpfung.
    @Test func templateNeverWritesThroughALink() throws {
        let t = try ToolDir()
        let outside = t.base.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: t.root.appendingPathComponent("roll-dice"), withDestinationURL: outside)
        let made = try t.catalog.createTemplate()
        #expect(made.lastPathComponent == "roll-dice-2")
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
        // tools/ selbst als Verknüpfung: abgelehnt, draußen entsteht nichts.
        try FileManager.default.removeItem(at: t.root)
        try FileManager.default.createSymbolicLink(at: t.root, withDestinationURL: outside)
        #expect(throws: HomeTarget.areaFailure(.tools)) { try t.catalog.createTemplate() }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
    }
}

extension ToolDir {
    init(base: URL) throws {
        self.base = base
        root = base.appendingPathComponent("tools", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
}

/// Echte kleine Skripte im Temp-Ordner.
@Suite struct ScriptRunnerTests {
    func run(_ script: String, args: [String] = [], env: [String: String] = ["PATH": "/usr/bin:/bin"], timeout: Duration = .seconds(5),
             grace: Duration = .seconds(2), stdoutLimit: Int = 16 * 1024) throws -> (ScriptOutput, URL) {
        let t = try ToolDir()
        let d = try t.tool("probe", script: script)
        var r = ScriptRequest(executable: d.appendingPathComponent("run.sh").path, directory: d.path, arguments: args, environment: env,
                              timeout: timeout)
        r.killGrace = grace
        r.stdoutLimit = stdoutLimit
        return (try ProcessScriptRunner.execute(r, cancelled: { false }).get(), d)
    }

    /// Werte kommen als einzelne argv-Einträge an: keine Shell, kein Zerlegen, kein Globbing, keine Ersetzung.
    @Test func argumentsAreNeverInterpreted() throws {
        let evil = ["; rm -rf ~", "$(touch boese)", "`touch boese2`", "*", "a b  c", "\"quote'", "--name"]
        let script = "#!/bin/sh\nfor a in \"$@\"; do printf '[%s]\\n' \"$a\"; done\nprintf 'env=[%s]\\n' \"$LOTSE_ARG_X\"\n"
        let (out, dir) = try run(script, args: evil, env: ["PATH": "/usr/bin:/bin", "LOTSE_ARG_X": "$(touch boese3); *"])
        #expect(out.status == .exited(0))
        #expect(out.stdout == evil.map { "[\($0)]\n" }.joined() + "env=[$(touch boese3); *]\n")
        for f in ["boese", "boese2", "boese3"] { #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(f).path)) }
    }

    /// Nur die übergebene Umgebung, Arbeitsordner = Tool-Ordner, stdin leer.
    @Test func environmentIsExactlyWhatWasGiven() throws {
        let (out, dir) = try run("#!/bin/sh\n/usr/bin/env | /usr/bin/sort\necho \"cwd=$(pwd -P)\"\ncat; echo \"stdin=$?\"\n",
                                 env: ["PATH": "/usr/bin:/bin", "HOME": "/tmp/h", "LOTSE_ARG_A": "1"])
        let lines = out.stdout.split(separator: "\n").map(String.init)
        let env = lines.filter { $0.contains("=") && !$0.hasPrefix("cwd=") && !$0.hasPrefix("stdin=") }
        // /bin/sh setzt selbst PWD, SHLVL und _ (die Shell, nicht Lotse).
        #expect(Set(env.map { String($0.prefix { $0 != "=" }) }).subtracting(["PWD", "SHLVL", "_", "OLDPWD"]) == ["PATH", "HOME", "LOTSE_ARG_A"])
        #expect(lines.contains("cwd=" + (SkillCatalog.canonical(dir.path) ?? "")))
        #expect(lines.contains("stdin=0"))
    }

    @Test func nonZeroExitWithStderr() throws {
        let (out, _) = try run("#!/bin/sh\necho teil\necho 'Ort unbekannt' >&2\nexit 3\n")
        #expect(out.status == .exited(3) && out.stdout == "teil\n" && out.stderr == "Ort unbekannt\n")
        let r = ScriptTools.result(out, name: "wetter", timeout: 30)
        #expect(r.isError && r.isObservation && r.foreignText && r.text == "Ort unbekannt")
        #expect(r.note == "Tool \"wetter\" failed (exit 3). Its error output is above.\nDo not repeat the identical call; fix an argument only if the error names one, otherwise tell the user.")
    }

    /// Zeitlimit: SIGTERM an die Gruppe beendet auch Kindprozesse; wer SIGTERM ignoriert, bekommt nach der Frist SIGKILL.
    @Test func timeoutKillsTheWholeGroup() throws {
        let (out, dir) = try run("#!/bin/sh\n/bin/sleep 30 &\necho $! > kind.pid\necho gestartet\n/bin/sleep 30\n", timeout: .milliseconds(500))
        #expect(out.status == .timedOut && out.stdout == "gestartet\n" && out.milliseconds < 3000)
        let pid = try #require(Int32(String(decoding: Data(contentsOf: dir.appendingPathComponent("kind.pid")), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(gone(pid))

        let (stubborn, _) = try run("#!/bin/sh\ntrap '' TERM\n/bin/sleep 30 & wait\n", timeout: .milliseconds(300), grace: .milliseconds(300))
        #expect(stubborn.status == .timedOut && stubborn.milliseconds < 3000)
    }

    func gone(_ pid: Int32) -> Bool {
        let end = Date().addingTimeInterval(3)
        while Date() < end {
            if kill(pid, 0) != 0, errno == ESRCH { return true }
            usleep(20_000)
        }
        return false
    }

    /// stdout auf das Limit gekürzt, ohne ein Zeichen zu zerschneiden; der Rest wird gelesen und gezählt.
    @Test func outputIsCutUTF8Safe() throws {
        let (out, _) = try run("#!/bin/sh\ni=0; while [ $i -lt 3000 ]; do printf 'ä'; i=$((i+1)); done\n", stdoutLimit: 1001)
        #expect(out.stdoutBytes == 6000 && out.stdout.utf8.count == 1000 && out.stdout.allSatisfy { $0 == "ä" } && out.stdoutTruncated)
        let r = ScriptTools.result(out, name: "x", timeout: 30)
        #expect(r.text.hasSuffix("[Truncated: the first 1000 B of 5.9 KB.]") && !r.isError && r.isObservation)
    }

    /// Ein Kind, das die Pipe offen hält, hält den Lauf nicht auf, und es läuft nach dem Ende des Skripts nicht weiter.
    @Test func backgroundChildIsEndedWithTheScript() throws {
        let (out, dir) = try run("#!/bin/sh\n/bin/sleep 30 &\necho $! > kind.pid\necho fertig\n")
        #expect(out.status == .exited(0) && out.stdout == "fertig\n" && out.milliseconds < 2000)
        let pid = try #require(Int32(String(decoding: Data(contentsOf: dir.appendingPathComponent("kind.pid")), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(gone(pid))
    }

    /// Mehr Ausgabe als der Pipe-Puffer (64 KB): das Skript blockiert nicht, gezählt wird alles, behalten das Limit.
    @Test func outputLargerThanThePipeBuffer() throws {
        let (out, _) = try run("#!/bin/sh\n/usr/bin/head -c 300000 /dev/zero | /usr/bin/tr '\\0' a\n/usr/bin/head -c 100000 /dev/zero | /usr/bin/tr '\\0' e >&2\n")
        #expect(out.status == .exited(0) && out.milliseconds < 3000)
        #expect(out.stdoutBytes == 300_000 && out.stdoutKept == 16 * 1024 && out.stdout.utf8.count == 16 * 1024 && out.stdoutTruncated)
        #expect(out.stderrBytes == 100_000 && out.stderrKept == 4 * 1024 && out.stderrTruncated)
        let r = ScriptTools.result(out, name: "x", timeout: 30)
        #expect(r.text.hasSuffix("[Truncated: the first 16 KB of 293 KB.]"))
    }

    /// Nullbytes fallen beim Dekodieren weg, ohne dass ein falscher Kürzungshinweis entsteht.
    @Test func nulBytesDoNotLookTruncated() throws {
        let (out, _) = try run("#!/bin/sh\nprintf 'a\\000b\\000c'\n")
        #expect(out.stdout == "abc" && out.stdoutBytes == 5 && !out.stdoutTruncated)
        #expect(ScriptTools.result(out, name: "x", timeout: 30).text == "abc")
    }

    /// Durch ein Signal beendet: Fehler mit Signalnummer.
    @Test func killedBySignal() throws {
        let (out, _) = try run("#!/bin/sh\necho bis hier >&2\nkill -9 $$\n")
        #expect(out.status == .signaled(9))
        let r = ScriptTools.result(out, name: "x", timeout: 30)
        #expect(r.isError && r.plainText == "bis hier\nTool \"x\" was ended by signal 9. Its error output is above.")
    }

    @Test func missingShebangIsALaunchError() throws {
        let t = try ToolDir()
        let d = try t.tool("ohne", script: "echo kein shebang\n")
        let r = ProcessScriptRunner.execute(ScriptRequest(executable: d.appendingPathComponent("run.sh").path, directory: d.path,
                                                          arguments: [], environment: [:], timeout: .seconds(2)), cancelled: { false })
        guard case .failure(let f) = r else { Issue.record("sollte nicht starten"); return }
        #expect(f.message.hasPrefix("The script cannot be started"))
    }

    @Test func cancellationStopsTheScript() async throws {
        let t = try ToolDir()
        let d = try t.tool("lang", script: "#!/bin/sh\n/bin/sleep 30\n")
        let request = ScriptRequest(executable: d.appendingPathComponent("run.sh").path, directory: d.path, arguments: [],
                                    environment: [:], timeout: .seconds(30))
        let task = Task { await ProcessScriptRunner().run(request) }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        let out = try await task.value.get()
        #expect(out.status == .cancelled)
    }

    @Test func localeFromLanguage() {
        #expect(ScriptEnvironment.locale("de-DE") == "de_DE.UTF-8")
        #expect(ScriptEnvironment.locale("en_us") == "en_US.UTF-8")
        #expect(ScriptEnvironment.locale("it") == "it_\(AppLanguage.it.speechLocale().region?.identifier ?? "IT").UTF-8")
        #expect(ScriptEnvironment.locale("xx") == "xx.UTF-8")
        #expect(ScriptEnvironment.locale("$(x)") == "en_US.UTF-8")
    }
}

/// Werkzeug-Anbieter: nur aktive Tools, Argumente geprüft, Lauf über den Runner, Ergebnis ist Fremdinhalt.
@Suite struct ScriptToolsTests {
    final class Active: @unchecked Sendable {
        private let lock = NSLock()
        private var names: Set<String>
        private var log: [(String, String)] = []
        init(_ names: Set<String>) { self.names = names }
        func set(_ n: Set<String>) { lock.withLock { names = n } }
        func check(_ n: String, _ folder: URL) -> Bool { lock.withLock { log.append((n, folder.path)); return names.contains(n) } }
        /// Geprüfte Ordner (Name, Pfad), dann geleert.
        func checked() -> [(String, String)] { lock.withLock { defer { log = [] }; return log } }
    }

    func make(_ t: ToolDir, active: Active, trace: TraceLog? = nil) -> ScriptTools {
        ScriptTools(catalog: t.catalog, runner: ProcessScriptRunner(),
                    environment: ScriptEnvironment(path: "/usr/bin:/bin", home: t.base.path, language: { "de-DE" }), trace: trace,
                    isActive: { active.check($0, $1) })
    }

    let echoScript = "#!/bin/sh\nprintf '%s|' \"$@\"\necho\nprintf 'ORT=%s TAGE=%s LAUT=%s DIR=%s LANG=%s HOME=%s\\n' \"$LOTSE_ARG_ORT\" \"$LOTSE_ARG_TAGE\" \"$LOTSE_ARG_LAUT\" \"$LOTSE_TOOL_DIR\" \"$LANG\" \"$HOME\"\n"

    func wetter(_ t: ToolDir) throws -> URL {
        try t.tool("wetter", head: """
            name: wetter
            description: Wetter für einen Ort.
            args:
              ort: {type: string, required: true}
              tage: {type: integer, default: 1, minimum: 1, maximum: 7}
              laut: {type: boolean}
            confirm: announce
            readonly: true
            """, script: echoScript)
    }

    // MARK: Argumenttyp `file` (Freiheit-Design B3)

    func upload(_ t: ToolDir) throws {
        try t.tool("hochladen", head: """
            name: hochladen
            description: Lädt eine Datei hoch.
            args:
              datei: {type: file, required: true, description: Die Datei.}
            confirm: ask
            """, script: "#!/bin/sh\nprintf '%s|%s' \"$LOTSE_ARG_DATEI\" \"$(cat \"$LOTSE_ARG_DATEI\")\"\n")
    }

    @Test func fileArgumentIsCheckedAndPassedAbsolute() async throws {
        let t = try ToolDir()
        try upload(t)
        let tools = ScriptTools(catalog: t.catalog, runner: ProcessScriptRunner(),
                                environment: ScriptEnvironment(path: "/usr/bin:/bin", home: t.base.path, language: { "de" }),
                                secrets: SecretPaths(home: t.base.path, lotseHome: nil), isActive: { _, _ in true })
        let fm = FileManager.default
        try fm.createDirectory(at: t.base.appendingPathComponent("Desktop"), withIntermediateDirectories: true)
        try fm.createDirectory(at: t.base.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
        try Data("Bericht".utf8).write(to: t.base.appendingPathComponent("Desktop/bericht.txt"))
        try Data("KEY".utf8).write(to: t.base.appendingPathComponent(".ssh/id_ed25519"))
        func call(_ path: String) -> ToolCall { ToolCall(id: "1", name: "hochladen", arguments: .object(["datei": .string(path)])) }

        let spec = try #require(await tools.specs(avoiding: []).first)
        #expect(spec.parameters["properties"]?["datei"]?["type"] == .string("string"))
        #expect(spec.parameters["properties"]?["datei"]?["description"]?.stringValue?.hasSuffix("Path to an existing file (absolute or ~/…).") == true)

        let ok = await tools.run(call("~/Desktop/bericht.txt"))
        #expect(!ok.isError && ok.text == SecretPaths.resolve(t.base.path, home: t.base.path) + "/Desktop/bericht.txt|Bericht"
                || ok.text == t.base.path + "/Desktop/bericht.txt|Bericht", "\(ok.text)")
        let shown = await tools.describe(call("~/Desktop/bericht.txt"))
        #expect(shown.text?.contains(L("Datei: %@ (%@)", "bericht.txt", "7 Byte")) == true || shown.text?.contains("bericht.txt (") == true,
                "\(shown.text ?? "")")

        let secret = await tools.run(call("~/.ssh/id_ed25519"))
        #expect(secret.isError && secret.text.contains("protected location") && !secret.text.contains("KEY"))
        let missing = await tools.run(call("~/Desktop/fehlt.txt"))
        #expect(missing.isError && missing.text.contains("datei names no existing file"))
        let folder = await tools.run(call("~/Desktop"))
        #expect(folder.isError && folder.text.contains("datei is not a regular file"))
        let relative = await tools.run(call("bericht.txt"))
        #expect(relative.isError && relative.text.contains("must be an absolute path"))
    }

    @Test func specsOnlyForActiveTools() async throws {
        let t = try ToolDir()
        try wetter(t)
        try t.tool("aus")
        try t.tool("kaputt", executable: false)
        let active = Active(["wetter", "kaputt"])
        let tools = make(t, active: active)
        let specs = await tools.specs(avoiding: [])
        #expect(specs.map(\.name) == ["wetter"])
        #expect(specs.first?.description == "Wetter für einen Ort." && specs.first?.parameters["required"] == .array([.string("ort")]))
    }

    @Test func runPassesArgvAndEnvironment() async throws {
        let t = try ToolDir()
        let dir = try wetter(t)
        let tools = make(t, active: Active(["wetter"]))
        _ = await tools.specs(avoiding: [])
        let call = ToolCall(id: "1", name: "wetter", arguments: J(["ort": "Bad Tölz; rm -rf ~", "laut": true]))
        let action = await tools.describe(call)
        #expect(action.kind == .script && action.scriptConfirm == .announce)
        #expect(action.summary == "Tool „wetter“ (ort: Bad Tölz; rm -rf ~, tage: 1, laut: true)")
        #expect(action.text == "ort: \"Bad Tölz; rm -rf ~\"\ntage: 1\nlaut: true")
        let r = await tools.run(call)
        let real = try #require(SkillCatalog.canonical(dir.path))
        #expect(!r.isError && r.isObservation)
        #expect(r.text == "--ort|Bad Tölz; rm -rf ~|--tage|1|--laut|\nORT=Bad Tölz; rm -rf ~ TAGE=1 LAUT=true DIR=\(real) LANG=de_DE.UTF-8 HOME=\(t.base.path)")
        let off = await tools.run(ToolCall(id: "2", name: "wetter", arguments: J(["ort": "X", "laut": false])))
        #expect(off.text.hasPrefix("--ort|X|--tage|1|\n") && off.text.contains("LAUT=false"))
    }

    @Test func invalidArgumentsGoBackToTheModel() async throws {
        let t = try ToolDir()
        try wetter(t)
        let tools = make(t, active: Active(["wetter"]))
        _ = await tools.specs(avoiding: [])
        let a = await tools.describe(ToolCall(id: "1", name: "wetter", arguments: J(["ort": "B", "tage": 9])))
        #expect(a.kind == .invalid && a.summary.contains("tage must be an integer from 1 to 7 (got number 9)"))
        let b = await tools.describe(ToolCall(id: "1", name: "wetter", arguments: J(["stadt": "B"])))
        #expect(b.kind == .invalid && b.summary.contains("stadt is not a parameter of this tool (allowed: ort, tage, laut)"))
        let c = await tools.run(ToolCall(id: "1", name: "wetter", arguments: .object([:])))
        #expect(c.isError && c.text.hasPrefix("Invalid arguments for wetter: ort is missing (required)"))
    }

    /// Wird ein Tool zwischen Rückfrage und Lauf inaktiv (geändert, abgeschaltet), läuft es nicht. Je Aufruf wird genau
    /// einmal geprüft (gehasht), im Lauf, und zwar am aufgelösten Ordner.
    @Test func activeIsCheckedOnceRightBeforeRunning() async throws {
        let t = try ToolDir()
        let dir = try wetter(t)
        let active = Active(["wetter"])
        let tools = make(t, active: active)
        _ = await tools.specs(avoiding: [])
        _ = active.checked()
        let call = ToolCall(id: "1", name: "wetter", arguments: J(["ort": "B"]))
        #expect(await tools.describe(call).kind == .script)
        #expect(!(await tools.run(call)).isError)
        let real = try #require(SkillCatalog.canonical(dir.path))
        #expect(active.checked().map { "\($0.0)@\($0.1)" } == ["wetter@\(real)"])
        #expect(await tools.describe(call).kind == .script)
        active.set([])
        let r = await tools.run(call)
        #expect(r.isError && r.text.hasPrefix("Tool \"wetter\" is no longer active (changed or turned off). Do not retry"))
        // Nach dem nächsten `specs` nicht mehr angeboten: schon die Rückfrage entfällt (ungültiger Aufruf).
        _ = await tools.specs(avoiding: [])
        #expect(await tools.describe(call).kind == .invalid)
    }

    /// Verknüpfter Tool-Ordner: geprüft und gestartet wird derselbe aufgelöste Ordner (ein Umbiegen der Verknüpfung nach der
    /// Prüfung wirkt nicht mehr auf diesen Lauf).
    @Test func linkedFolderIsResolvedOnceForCheckAndLaunch() async throws {
        let t = try ToolDir()
        let elsewhere = t.base.appendingPathComponent("extern", isDirectory: true)
        let target = elsewhere.appendingPathComponent("echt", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try Data("---\nname: verlinkt\ndescription: D\n---\n".utf8).write(to: target.appendingPathComponent("TOOL.md"))
        try Data("#!/bin/sh\necho \"$LOTSE_TOOL_DIR\"\n".utf8).write(to: target.appendingPathComponent("run.sh"))
        chmod(target.appendingPathComponent("run.sh").path, 0o755)
        try FileManager.default.createSymbolicLink(at: t.root.appendingPathComponent("verlinkt"), withDestinationURL: target)
        let active = Active(["verlinkt"])
        let tools = make(t, active: active)
        _ = await tools.specs(avoiding: [])
        let real = try #require(SkillCatalog.canonical(target.path))
        #expect(active.checked().map(\.1) == [real])
        let r = await tools.run(ToolCall(id: "1", name: "verlinkt", arguments: .object([:])))
        #expect(r.text == real && active.checked().map(\.1) == [real])
    }

    /// Die Rückfrage bekommt alle Werte ganz; ein Zeilenumbruch im Wert kann keine weitere Argumentzeile vortäuschen.
    @Test func confirmationTextShowsFullValuesUnambiguously() async throws {
        let t = try ToolDir()
        try wetter(t)
        let tools = make(t, active: Active(["wetter"]))
        _ = await tools.specs(avoiding: [])
        let long = String(repeating: "x", count: 200) + " ENDE"
        let a = await tools.describe(ToolCall(id: "1", name: "wetter", arguments: J(["ort": "A\ntage: 2 \"z\"\u{202E}", "tage": 3])))
        #expect(a.text == "ort: \"A\\ntage: 2 \\\"z\\\"⍰\"\ntage: 3")
        let b = await tools.describe(ToolCall(id: "1", name: "wetter", arguments: J(["ort": long])))
        #expect(b.text?.contains(" ENDE\"") == true && !b.summary.contains("ENDE"))
    }

    /// Kollision mit einem eingebauten oder MCP-Namen: `tool_<name>`; ist auch der belegt, fehlt das Tool.
    @Test func collidingNamesGetPrefix() async throws {
        let t = try ToolDir()
        try t.tool("open")
        try t.tool("skill")
        let tools = make(t, active: Active(["open", "skill"]))
        let specs = await tools.specs(avoiding: ["open", "skill", "tool_skill"])
        #expect(specs.map(\.name) == ["tool_open"])
        #expect(tools.reservedNames == ["open", "skill", "tool_skill"])
        let r = await tools.run(ToolCall(id: "1", name: "tool_open", arguments: .object([:])))
        #expect(r.text == "ok" && !r.isError)
        #expect(await tools.describe(ToolCall(id: "1", name: "open", arguments: .object([:]))).kind == .invalid)
        #expect(ScriptTools.exposedName("wetter", taken: ["open"]) == "wetter")
    }

    /// Im Executor: eingebaute und MCP-Werkzeuge behalten ihren Namen, das Skript-Tool weicht aus.
    @Test func executorGivesScriptToolsTheOtherNames() async throws {
        let t = try ToolDir()
        try t.tool("open")
        try t.tool("wetter")
        let builtin = FakeProvider(names: ["open"])
        let tools = make(t, active: Active(["open", "wetter"]))
        let mcp = FakeProvider(names: ["wetter"])
        let executor = ToolExecutor(providers: [builtin, tools, mcp], policy: { ApprovalPolicy() },
                                    announcer: FakeAnnouncer(), confirmer: FakeConfirmer(answer: .yes))
        let names = await executor.specs().map(\.name)
        #expect(names == ["open", "tool_open", "tool_wetter", "wetter"])
    }

    /// MCP weicht auch aus (`yieldsNames`, V2 Aufgabe 7), aber nur den festen Werkzeugen; Skript-Tools weichen zusätzlich MCP aus.
    @Test func executorAsksYieldingProvidersFromTheBack() async throws {
        struct YieldingMCP: ToolProvider {
            var yieldsNames: Bool { true }
            func specs() async -> [ToolSpec] { await specs(avoiding: []) }
            func specs(avoiding taken: Set<String>) async -> [ToolSpec] {
                let gw = MCPServerConfig(name: "gw", transport: .stdio(command: "x", args: [], env: [:]), prefix: false)
                return MCPToolNames.expose([(gw, ["open", "wetter"].map { ToolSpec(name: $0, description: "", parameters: .object([:])) })],
                                           avoiding: taken).map(\.spec)
            }
            func describe(_ call: ToolCall) async -> ActionDescription { ActionDescription(kind: .mcp, summary: "x") }
            func run(_ call: ToolCall) async -> ToolResult { .ok("ok") }
        }
        let t = try ToolDir()
        try t.tool("open")
        try t.tool("wetter")
        let executor = ToolExecutor(providers: [FakeProvider(names: ["open"]), make(t, active: Active(["open", "wetter"])), YieldingMCP()],
                                    policy: { ApprovalPolicy() }, announcer: FakeAnnouncer(), confirmer: FakeConfirmer(answer: .yes))
        #expect(await executor.specs().map(\.name) == ["open", "tool_open", "tool_wetter", "gw_open", "wetter"])
    }

    @Test func traceRecordsExitAndDuration() async throws {
        let t = try ToolDir()
        try t.tool("fehler", script: "#!/bin/sh\necho kaputt >&2\nexit 2\n")
        let traceDir = t.base.appendingPathComponent("trace")
        let trace = TraceLog(directory: traceDir, enabled: true)
        let tools = make(t, active: Active(["fehler"]), trace: trace)
        _ = await tools.specs(avoiding: [])
        let r = await tools.run(ToolCall(id: "1", name: "fehler", arguments: .object([:])))
        #expect(r.isError && r.plainText.contains("exit 2") && r.plainText.hasPrefix("kaputt\nTool"))
        let file = try #require(FileManager.default.contentsOfDirectory(at: traceDir, includingPropertiesForKeys: nil).first)
        let line = try #require(String(decoding: Data(contentsOf: file), as: UTF8.self).split(separator: "\n").first)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(json["kind"] as? String == "script" && json["name"] as? String == "fehler" && json["exit"] as? Int == 2)
        #expect(json["status"] as? String == "exited" && json["stderrBytes"] as? Int == 7 && json["ms"] is Int)
    }
}

/// Rückfragen bei Skript-Tools (Toolkit-Design, „Eigene Tools“ und Entscheidung 2).
@Suite struct ScriptToolPolicyTests {
    func risk(_ confirm: ToolConfirm, tainted: Bool = false, level: ApprovalLevel = .auto, readOnly: Bool = false) -> ApprovalPolicyTests.Expect {
        ApprovalPolicyTests.kind(ApprovalPolicy(approvals: ApprovalSettings(level: level))
            .risk(for: ActionDescription(kind: .script, summary: "s", scriptConfirm: confirm), tainted: tainted, readOnly: readOnly))
    }

    /// „Auto“ vor Fremdinhalt: `ask` geht an den Prüfer, `announce` kündigt an, `never` bleibt still.
    @Test func autoWithoutForeignContent() {
        #expect(risk(.ask) == .judge)
        #expect(risk(.announce) == .announce)
        #expect(risk(.never) == .free)
    }

    /// Nach Fremdinhalt fragt in „Auto“ jedes schreibende Skript-Tool; ein lesendes (`readonly`) gilt wie vorher.
    @Test func autoAfterForeignContentAlwaysAsks() {
        for c in ToolConfirm.allCases {
            #expect(risk(c, tainted: true) == .confirm)
            #expect(risk(c, tainted: true, readOnly: true) == risk(c))
        }
    }

    /// „Alles fragen“: jedes Skript-Tool fragt, nur ein lesendes vor Fremdinhalt nicht.
    @Test func askAll() {
        for c in ToolConfirm.allCases {
            #expect(risk(c, level: .askAll) == .confirm)
            #expect(risk(c, level: .askAll, readOnly: true) == .free)
        }
    }

    /// „Bypass“: ask wird ankündigen, nach Fremdinhalt wird angekündigt, never bleibt ohne Fremdinhalt still.
    @Test func bypass() {
        #expect(risk(.ask, level: .bypass) == .announce)
        #expect(risk(.announce, level: .bypass) == .announce)
        #expect(risk(.never, level: .bypass) == .free)
        for c in ToolConfirm.allCases { #expect(risk(c, tainted: true, level: .bypass) == .announce) }
    }

    /// Das Ergebnis eines Skript-Tools ist Fremdinhalt: danach fragt auch ein `never`-Tool.
    @Test func resultTaintsTheTurn() async throws {
        let t = try ToolDir()
        try t.tool("still", head: "name: still\ndescription: D\nconfirm: never")
        let tools = ScriptTools(catalog: t.catalog, runner: ProcessScriptRunner(),
                                environment: ScriptEnvironment(path: "/usr/bin:/bin", home: t.base.path, language: { "de-DE" }),
                                isActive: { _, _ in true })
        let confirmer = FakeConfirmer(answer: .yes)
        let executor = ToolExecutor(providers: [tools], policy: { ApprovalPolicy() }, announcer: FakeAnnouncer(), confirmer: confirmer)
        await executor.beginTurn(userText: "x")
        #expect(await executor.execute(ToolCall(id: "1", name: "still", arguments: .object([:]))).text.contains("›\nok\n‹/external"))
        #expect(confirmer.asked.isEmpty)
        #expect(await executor.tainted)
        _ = await executor.execute(ToolCall(id: "2", name: "still", arguments: .object([:])))
        #expect(confirmer.asked.count == 1)
    }
}

/// Bestätigter Stand für Tools: neu oder geändert → inaktiv; führt immer Code aus.
@Suite struct ToolApprovalTests {
    @Test func newAndChangedToolsAreInactive() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-tool-home-\(UUID().uuidString)", isDirectory: true)
        let home = LotseHome(root: base)
        let t = try ToolDir(base: base)
        #expect(t.root == home.toolsDirectory)
        let approved = ApprovedState.standard(home)
        approved.load(approveExisting: true)
        let dir = try t.tool("wetter", script: "#!/bin/sh\necho 1\n")
        #expect(approved.status(.tool, "wetter") == .new && !approved.isEffective(.tool, "wetter"))
        let change = try #require(approved.pending().first { $0.kind == .tool })
        #expect(change.runsCode && change.diff.contains("Neu: TOOL.md") && change.diff.contains("Neu: run.sh (ausführbar)")
            && change.diff.contains("+ echo 1"))
        #expect(try approved.approve(change))
        #expect(approved.isEffective(.tool, "wetter"))
        // Nur das Ausführbar-Bit ändern reicht, damit das Tool wartet.
        chmod(dir.appendingPathComponent("run.sh").path, 0o644)
        #expect(approved.status(.tool, "wetter") == .changed && !approved.isEffective(.tool, "wetter"))
        chmod(dir.appendingPathComponent("run.sh").path, 0o755)
        #expect(approved.isEffective(.tool, "wetter"))
        try Data("#!/bin/sh\necho 2\n".utf8).write(to: dir.appendingPathComponent("run.sh"))
        #expect(approved.status(.tool, "wetter") == .changed)
        let diff = try #require(approved.pending().first { $0.kind == .tool }).diff
        #expect(diff.contains("− echo 1") && diff.contains("+ echo 2"))
        #expect(ApprovalTexts.meanwhile(.tool, isNew: true).hasPrefix(ApprovalTexts.toolRunsCode))
        #expect(FolderSource(kind: .tool, root: t.root).runsCode(Snapshot(files: [])))
        #expect(!FolderSource(kind: .skill, root: t.root).runsCode(Snapshot(files: [])))
    }
}

/// Abgeschaltete Tools in settings.json: abschalten gilt sofort, einschalten von außen erst nach Bestätigung.
@Suite struct DisabledToolsRulesTests {
    @Test func externalReEnableWaits() {
        var s = Settings()
        s.disabledTools = ["wetter", "notiz"]
        let rules = ApprovalRules(s)
        var outside = s
        outside.disabledTools = ["notiz"]
        let pending = rules.applyExternal(outside)
        #expect(pending?.enabledTools == ["wetter"])
        #expect(rules.effective.disabledTools.sorted() == ["notiz", "wetter"])
        #expect(pending?.question == "settings.json wurde von außen geändert: Tool „wetter“ eingeschaltet. Übernehmen?")
        #expect(pending?.detail(hasKey: { _ in false }) == "+ Tool „wetter“ einschalten")
        let confirmed = rules.confirm(try! #require(pending), onto: outside)
        #expect(confirmed?.disabledTools == ["notiz"] && rules.effective.disabledTools == ["notiz"])
    }

    @Test func externalDisableAppliesAtOnce() {
        let rules = ApprovalRules(Settings())
        var outside = Settings()
        outside.disabledTools = ["wetter"]
        #expect(rules.applyExternal(outside) == nil)
        #expect(rules.effective.disabledTools == ["wetter"])
    }

    @Test func settingsRoundTrip() throws {
        var s = Settings()
        s.disabledTools = ["a"]
        let data = try JSONEncoder().encode(s)
        #expect(try Settings.decode(data).disabledTools == ["a"])
        #expect(try Settings.decode(Data("{}".utf8)).disabledTools.isEmpty)
    }
}

/// Testwerte als JSON: Dictionary, Array, String, Int, Double, Bool, NSNull.
func J(_ v: Any) -> JSONValue {
    switch v {
    case let j as JSONValue: return j
    case is NSNull: return .null
    case let b as Bool: return .bool(b)
    case let i as Int: return .number(Double(i))
    case let d as Double: return .number(d)
    case let s as String: return .string(s)
    case let a as [Any]: return .array(a.map(J))
    case let o as [String: Any]: return .object(o.mapValues(J))
    default: fatalError("kein JSON: \(v)")
    }
}
