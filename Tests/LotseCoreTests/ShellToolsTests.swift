import Foundation
import Testing
@testable import LotseCore

/// Werkzeug `shell` (Freiheit-Design B2). Die Läufe gehen durch das echte `sandbox-exec` mit einem Zuhause und Scratchpad im
/// Temp-Ordner (nie das echte); Netz nur gegen einen Server auf 127.0.0.1.
@Suite struct ShellToolsTests {
    struct Rig {
        let root: URL
        let home: String
        let scratch: Scratchpad
        let tools: ShellTools

        init(enabled: Bool = true) throws {
            let base = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-shell-\(UUID().uuidString)", isDirectory: true)
            let fm = FileManager.default
            for d in ["home/Desktop", "home/Documents", "home/Downloads", "home/.ssh", "home/projekt"] {
                try fm.createDirectory(at: base.appendingPathComponent(d), withIntermediateDirectories: true)
            }
            // Rechte ausdrücklich: `NoticeSocket` setzt beim Binden kurz die prozessweite umask (parallele Tests).
            for d in ["", "home", "home/Desktop", "home/Documents", "home/Downloads", "home/.ssh", "home/projekt"] {
                chmod(base.appendingPathComponent(d).path, 0o700)
            }
            root = URL(fileURLWithPath: SecretPaths.resolve(base.path, home: NSHomeDirectory()), isDirectory: true)
            home = root.appendingPathComponent("home").path
            try "-----BEGIN DEMO KEY-----".write(toFile: home + "/.ssh/id_ed25519", atomically: true, encoding: .utf8)
            try "token=geheim".write(toFile: home + "/projekt/.env", atomically: true, encoding: .utf8)
            try "Bericht".write(toFile: home + "/Desktop/bericht.txt", atomically: true, encoding: .utf8)
            scratch = Scratchpad(root: root.appendingPathComponent("scratch", isDirectory: true))
            tools = ShellTools(scratch: scratch, home: home, secrets: SecretPaths(home: home, lotseHome: nil), runner: ProcessScriptRunner(),
                               environment: ScriptEnvironment(path: "/usr/bin:/bin:/usr/sbin:/sbin", home: home, language: { "de" }),
                               enabled: { enabled })
        }

        func run(_ command: String, network: Bool = false, write: Bool = false) async -> ToolResult {
            await tools.run(ToolCall(id: "1", name: "shell", arguments: .object([
                "command": .string(command), "network": .bool(network), "write": .bool(write)])))
        }

        func cleanup() { try? FileManager.default.removeItem(at: root) }
    }

    @Test func offeredOnlyWhenEnabled() async throws {
        let off = try Rig(enabled: false); defer { off.cleanup() }
        #expect(await off.tools.specs().isEmpty)
        #expect(await off.tools.run(ToolCall(id: "1", name: "shell", arguments: .object(["command": .string("ls")]))).isError)
        let on = try Rig(); defer { on.cleanup() }
        let specs = await on.tools.specs()
        #expect(specs.map(\.name) == ["shell"] && specs[0].readOnly == false)
        #expect(specs[0].parameters["properties"]?.objectValue?.keys.sorted() == ["command", "network", "write"])
        #expect(specs[0].parameters["required"] == .array([.string("command")]))
    }

    @Test func describeNamesAccessAndShowsTheWholeCommand() async throws {
        let r = try Rig(); defer { r.cleanup() }
        func describe(_ args: [String: JSONValue]) async -> ActionDescription {
            await r.tools.describe(ToolCall(id: "1", name: "shell", arguments: .object(args)))
        }
        let pure = await describe(["command": .string("ls ~/Desktop\nduf\t-a")])
        #expect(pure.kind == .shell && pure.shell == ShellAccess() && pure.readOnly == true)
        #expect(pure.text == "ls ~/Desktop\nduf␉-a" && pure.title == L("Befehl ausführen"))
        let net = await describe(["command": .string("curl https://example.com"), "network": .bool(true)])
        #expect(net.shell == ShellAccess(network: true) && net.readOnly == false && net.title == L("Befehl mit Internet ausführen"))
        let write = await describe(["command": .string("cp a ~/Desktop/"), "write": .bool(true)])
        #expect(write.shell == ShellAccess(write: true) && write.readOnly == false)
        for bad: [String: JSONValue] in [[:], ["command": .string("  ")], ["command": .number(1)], ["command": .string("ls"), "network": .string("yes")],
                                         ["command": .string("ls"), "sudo": .bool(true)]] {
            #expect(await describe(bad).kind == .invalid, "\(bad)")
        }
    }

    @Test func pureRunWorksInTheScratchpadAndIsForeign() async throws {
        let r = try Rig(); defer { r.cleanup() }
        let out = await r.run("pwd; echo hallo > note.txt; cat note.txt; cat $HOME/Desktop/bericht.txt; echo; rm note.txt && echo weg")
        #expect(!out.isError && out.isObservation && out.foreignText)
        #expect(out.text == "\(r.scratch.path)\nhallo\nBericht\nweg")
    }

    @Test func onlyAFewVariablesAndNoStartupFiles() async throws {
        let r = try Rig(); defer { r.cleanup() }
        setenv("LOTSE_TEST_SECRET", "geheim", 1)
        defer { unsetenv("LOTSE_TEST_SECRET") }
        try "export AUS_ZSHENV=1".write(toFile: r.home + "/.zshenv", atomically: true, encoding: .utf8)
        let out = await r.run("env")
        let names = Set(out.text.split(separator: "\n").compactMap { $0.split(separator: "=").first.map(String.init) })
        #expect(names.isSubset(of: ["PATH", "HOME", "LANG", "LC_ALL", "TMPDIR", "LOTSE_SCRATCH", "PWD", "OLDPWD", "SHLVL", "_", "LOGNAME"]), "\(names)")
        #expect(names.isSuperset(of: ["PATH", "HOME", "LANG", "TMPDIR", "LOTSE_SCRATCH"]))
        #expect(out.text.contains("LANG=de_DE.UTF-8"))
    }

    @Test func secretsCannotBeRead() async throws {
        let r = try Rig(); defer { r.cleanup() }
        for command in ["cat $HOME/.ssh/id_ed25519", "ls $HOME/.ssh", "cat $HOME/projekt/.env", "ln -s $HOME/.ssh/id_ed25519 k && cat k",
                        "ln $HOME/.ssh/id_ed25519 h && cat h", "cp $HOME/projekt/.env e && cat e", "cat $HOME/.SSH/ID_ED25519"] {
            let out = await r.run(command)
            #expect(out.isError && !out.text.contains("DEMO KEY") && !out.text.contains("geheim"), "\(command): \(out.text)")
            #expect(out.note?.contains("The sandbox blocked it") == true, "\(command)")
        }
        #expect(!(await r.run("cat $HOME/projekt/.env")).text.contains("token"))
        // Name und Größe bleiben sichtbar: `ls -l` in einem Projekt mit `.env` geht.
        let listing = await r.run("ls -la $HOME/projekt")
        #expect(!listing.isError && listing.text.contains(".env"))
    }

    @Test func outsideTheScratchpadOnlyNewFilesAndOnlyWithWrite() async throws {
        let r = try Rig(); defer { r.cleanup() }
        let desktop = r.home + "/Desktop"
        #expect(await r.run("echo neu > $HOME/Desktop/neu.txt").isError)
        #expect(!FileManager.default.fileExists(atPath: desktop + "/neu.txt"))
        let made = await r.run("echo neu > $HOME/Desktop/neu.txt && mkdir $HOME/Documents/ordner && echo x > liste.txt && cp liste.txt $HOME/Downloads/",
                               write: true)
        #expect(!made.isError, "\(made.text) \(made.note ?? "")")
        #expect(try String(contentsOfFile: desktop + "/neu.txt", encoding: .utf8) == "neu\n")
        #expect(FileManager.default.fileExists(atPath: r.home + "/Downloads/liste.txt"))
        // Nichts überschreiben, anhängen, löschen oder wegbenennen, auch mit write.
        for command in ["echo weg > $HOME/Desktop/bericht.txt", "echo mehr >> $HOME/Desktop/bericht.txt", "rm $HOME/Desktop/bericht.txt",
                        "mv $HOME/Desktop/bericht.txt $HOME/Desktop/b2.txt", "rm -rf $HOME/Documents/ordner", "echo x > $HOME/projekt/neu.txt"] {
            #expect(await r.run(command, write: true).isError, "\(command)")
        }
        #expect(try String(contentsOfFile: desktop + "/bericht.txt", encoding: .utf8) == "Bericht")
        #expect(FileManager.default.fileExists(atPath: r.home + "/Documents/ordner"))
    }

    @Test func networkOnlyWithTheFlag() async throws {
        let r = try Rig(); defer { r.cleanup() }
        let server = try LocalHTTPServer { _ in .init(body: Data("Hallo vom Server".utf8)) }
        let blocked = await r.run("curl -sS -m 5 \(server.base)/x")
        #expect(blocked.isError && !blocked.text.contains("Hallo vom Server"))
        let fetched = await r.run("curl -sS -m 5 \(server.base)/x", network: true)
        #expect(!fetched.isError && fetched.text == "Hallo vom Server")
    }

    @Test func profileBlocksAppsKeychainAndShortcutsAlways() throws {
        let r = try Rig(); defer { r.cleanup() }
        let sandbox = ShellSandbox(scratch: r.scratch.path, home: r.home, secrets: SecretPaths(home: r.home, lotseHome: nil))
        for access in [ShellAccess(), ShellAccess(network: true, write: true)] {
            let p = sandbox.profile(access)
            for rule in ["(deny lsopen)", "(deny appleevent-send)", "com.apple.SecurityServer", "/usr/bin/shortcuts", "(deny file-write*)"] {
                #expect(p.contains(rule), "\(rule)")
            }
            #expect(p.contains("(deny network*)") == !access.network)
            #expect(p.contains("file-write-create") == access.write)
        }
        #expect(ShellSandbox.quoted("a\"b\\c") == #""a\"b\\c""#)
    }

    @Test func resultNotesSitBehindTheOutput() {
        let failed = ShellTools.result(ScriptOutput(status: .exited(6), stderr: "curl: (6) Could not resolve host: example.com"), access: ShellAccess())
        #expect(failed.isError && failed.foreignText && failed.text == "[stderr]\ncurl: (6) Could not resolve host: example.com")
        #expect(failed.note == "Exit code 6. There is no internet without network: true.")
        let empty = ShellTools.result(ScriptOutput(status: .exited(0)), access: ShellAccess())
        #expect(!empty.isError && !empty.foreignText && empty.text == "(No output.)" && empty.isObservation)
        let timedOut = ShellTools.result(ScriptOutput(status: .timedOut, stdout: "halb"), access: ShellAccess())
        #expect(timedOut.isError && timedOut.note?.contains("exceeded 60 s") == true)
    }
}

extension ShellToolsTests {
    /// Mit Internet zeigt die Karte genannte Dateien mit Größe und die Hosts als Ziel (B3).
    @Test func uploadShowsFileAndTarget() async throws {
        let r = try Rig(); defer { r.cleanup() }
        try r.scratch.prepare()
        let path = try r.scratch.write(Data("png".utf8), prefix: "screenshot", ext: "png", date: Date(timeIntervalSince1970: 0), timeZone: .gmt)
        let command = "curl -F file=@\(path) https://files.example/upload"
        let net = await r.tools.describe(ToolCall(id: "1", name: "shell", arguments: .object(["command": .string(command), "network": .bool(true)])))
        let lines = net.text?.split(separator: "\n").map(String.init) ?? []
        #expect(lines.count == 3 && lines[1].contains((path as NSString).lastPathComponent) && lines[2] == L("Geht an: %@", "files.example"))
        let local = await r.tools.describe(ToolCall(id: "1", name: "shell", arguments: .object(["command": .string(command)])))
        #expect(local.text == command)
    }
}
