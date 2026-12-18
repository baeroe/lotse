import Foundation
import Testing
@testable import LotseCore

/// Nur in Temp-Ordnern: das echte `~/.claude`, `~/.codex` und `~/.pi` fasst kein Test an.
@Suite struct HookInstallerTests {
    struct Fixture {
        let root: URL
        let home: URL
        let installer: HookInstaller
        var backups: [String] { (try? FileManager.default.contentsOfDirectory(atPath: installer.backups.path))?.sorted() ?? [] }
    }

    func fixture(_ dirs: [String] = [".claude", ".codex", ".pi/agent"], lotse: String = "/Applications/Lotse's.app/Contents/MacOS/Lotse") throws -> Fixture {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("hooks-" + UUID().uuidString.prefix(8))
        let home = root.appendingPathComponent("home", isDirectory: true)
        for d in dirs { try FileManager.default.createDirectory(at: home.appendingPathComponent(d), withIntermediateDirectories: true) }
        let installer = HookInstaller(home: home, backups: root.appendingPathComponent("lotse/backups/hooks"), lotse: lotse,
                                      now: { Date(timeIntervalSince1970: 1_800_000_000) })
        return Fixture(root: root, home: home, installer: installer)
    }

    static let foreign = """
        {
          "model": "opus",
          "hooks": {
            "SessionStart": [{"matcher": "^(startup|resume)$", "hooks": [{"type": "command", "command": "bash '/x/herdr-agent-state.sh' session", "timeout": 10}]}],
            "PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "rtk hook claude"}]}]
          }
        }
        """

    @Test func claudeInstallKeepsForeignHooksAndIsIdempotent() throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        let file = f.installer.file(.claude)
        try Data(Self.foreign.utf8).write(to: file)
        #expect(f.installer.state(.claude).status == .off)

        let first = try f.installer.install(.claude)
        guard case .changed(let backup?) = first else { Issue.record("keine Sicherung: \(first)"); return }
        #expect(try String(contentsOf: backup, encoding: .utf8) == Self.foreign)
        #expect(f.installer.state(.claude).status == .on)

        let root = try #require(JSONValue.parse(Data(contentsOf: file)).objectValue)
        #expect(root["model"] == .string("opus"))
        let hooks = try #require(root["hooks"]?.objectValue)
        #expect(hooks["PreToolUse"]?.arrayValue?.count == 1)
        #expect(hooks["SessionStart"]?.arrayValue?.count == 2)  // herdr bleibt, eigener dazu
        let notification = try #require(hooks["Notification"]?.arrayValue?.first)
        #expect(notification["matcher"] == .string("permission_prompt|elicitation_dialog"))
        let command = try #require(notification["hooks"]?.arrayValue?.first?["command"]?.stringValue)
        #expect(command == #"[ -x '/Applications/Lotse'\''s.app/Contents/MacOS/Lotse' ] && '/Applications/Lotse'\''s.app/Contents/MacOS/Lotse' session --agent claude --state waiting --pid "$PPID" --hook-input >/dev/null 2>&1 || true # lotse-session-hook"#)
        #expect(Set(hooks.keys) == ["SessionStart", "PreToolUse", "UserPromptSubmit", "PostToolUse", "Notification", "Stop", "SessionEnd"])

        // Zweites Einrichten: nichts geändert, keine zweite Sicherung.
        #expect(try f.installer.install(.claude) == .unchanged)
        #expect(f.backups.count == 1)

        // Entfernen: nur die eigenen, das Fremde wie vorher.
        guard case .changed = try f.installer.uninstall(.claude) else { Issue.record("nicht entfernt"); return }
        #expect(try JSONValue.parse(Data(contentsOf: file)) == JSONValue.parse(Data(Self.foreign.utf8)))
        #expect(f.installer.state(.claude).status == .off)
        #expect(try f.installer.uninstall(.claude) == .unchanged)
    }

    @Test func outdatedWhenLotseMoved() throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        _ = try f.installer.install(.claude)
        let moved = HookInstaller(home: f.home, backups: f.installer.backups, lotse: "/neu/Lotse")
        #expect(moved.state(.claude).status == .outdated)
        _ = try moved.install(.claude)
        #expect(moved.state(.claude).status == .on)
        let text = try String(contentsOf: moved.file(.claude), encoding: .utf8)
        #expect(!text.contains("Lotse'\\''s") && text.components(separatedBy: "lotse-session-hook").count == 7)
    }

    @Test func brokenFilesAreNeverWritten() throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        let file = f.installer.file(.claude)
        try Data("{ kaputt".utf8).write(to: file)
        guard case .broken = f.installer.state(.claude).status else { Issue.record("nicht broken"); return }
        #expect(throws: HomeEditor.Failure.self) { try f.installer.install(.claude) }
        #expect(throws: HomeEditor.Failure.self) { try f.installer.uninstall(.claude) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "{ kaputt")
        try Data("[1, 2]".utf8).write(to: file)
        #expect(throws: HomeEditor.Failure.self) { try f.installer.install(.claude) }
        #expect(f.backups.isEmpty)
    }

    @Test func missingAgentIsNotCreated() throws {
        let f = try fixture([]); defer { try? FileManager.default.removeItem(at: f.root) }
        for a in HookAgent.allCases {
            #expect(f.installer.state(a).status == .missing)
            #expect(throws: HomeEditor.Failure.self) { try f.installer.install(a) }
        }
        #expect(!FileManager.default.fileExists(atPath: f.home.appendingPathComponent(".claude").path))
    }

    @Test func newFileWithoutBackupAndSymlinkStays() throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        // Ohne settings.json: neu angelegt, nichts zu sichern.
        #expect(try f.installer.install(.claude) == .changed(backup: nil))
        // Verknüpfung (Dotfiles): bleibt Verknüpfung, das Ziel ändert sich.
        let dotfiles = f.root.appendingPathComponent("dotfiles-hooks.json")
        try Data("{}".utf8).write(to: dotfiles)
        try FileManager.default.createSymbolicLink(at: f.installer.file(.codex), withDestinationURL: dotfiles)
        _ = try f.installer.install(.codex)
        let attrs = try FileManager.default.attributesOfItem(atPath: f.installer.file(.codex).path)
        #expect(attrs[.type] as? FileAttributeType == .typeSymbolicLink)
        #expect(try String(contentsOf: dotfiles, encoding: .utf8).contains("PermissionRequest"))
        #expect(f.installer.state(.codex).status == .on)
    }

    @Test func codexNotes() throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        #expect(f.installer.state(.codex).notes.count == 1)  // Vertrauen in /hooks
        try Data("model = \"x\"\n[features]\nhooks = false # aus\n".utf8).write(to: f.home.appendingPathComponent(".codex/config.toml"))
        #expect(f.installer.state(.codex).notes.count == 2)
        #expect(HookInstaller.codexHooksDisabled("[features]\ncodex_hooks = false"))
        #expect(HookInstaller.codexHooksDisabled("features.hooks = false"))
        #expect(!HookInstaller.codexHooksDisabled("[other]\nhooks = false\n[features]\nhooks = true"))
    }

    @Test func piExtensionIsOwnFileOnly() throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        #expect(f.installer.state(.pi).status == .off)
        #expect(try f.installer.install(.pi) == .changed(backup: nil))
        let text = try String(contentsOf: f.installer.file(.pi), encoding: .utf8)
        #expect(text.hasPrefix("// lotse-session-hook"))
        #expect(text.contains(#"const LOTSE = "/Applications/Lotse's.app/Contents/MacOS/Lotse";"#))
        #expect(text.contains("execFile(LOTSE, args"))
        #expect(f.installer.state(.pi).status == .on)
        #expect(try f.installer.install(.pi) == .unchanged)
        guard case .changed(let backup?) = try f.installer.uninstall(.pi) else { Issue.record("keine Sicherung"); return }
        #expect(FileManager.default.fileExists(atPath: backup.path))
        #expect(!FileManager.default.fileExists(atPath: f.installer.file(.pi).path))
        // Fremde Datei am selben Platz: nie angefasst.
        try Data("// meins\n".utf8).write(to: f.installer.file(.pi))
        guard case .broken = f.installer.state(.pi).status else { Issue.record("nicht broken"); return }
        #expect(throws: HomeEditor.Failure.self) { try f.installer.install(.pi) }
        #expect(throws: HomeEditor.Failure.self) { try f.installer.uninstall(.pi) }
        #expect(try String(contentsOf: f.installer.file(.pi), encoding: .utf8) == "// meins\n")
    }

    @Test func commandLine() throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        let status = HooksCommand.run(["status"], installer: f.installer)
        #expect(status.code == 0 && status.stdout.contains("claude: off (~/.claude/settings.json)"))
        let install = HooksCommand.run(["install", "claude"], installer: f.installer)
        #expect(install.code == 0 && install.stdout.contains("hooks installed"))
        #expect(HooksCommand.run(["status", "claude"], installer: f.installer).stdout == "claude: on (~/.claude/settings.json)\n")
        #expect(HooksCommand.run(["install", "cursor"], installer: f.installer).code == 2)
        #expect(HooksCommand.run(["install"], installer: f.installer).code == 2)
        #expect(HooksCommand.run(["uninstall", "claude"], installer: f.installer).stdout.contains("hooks removed"))
    }

    @Test func detectsInstalledAgents() throws {
        let f = try fixture([".claude"]); defer { try? FileManager.default.removeItem(at: f.root) }
        let bin = f.root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: bin.appendingPathComponent("pi").path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        #expect(AgentDetection.installed(home: f.home, path: "/nirgends:\(bin.path)") == [.claude, .pi])
        #expect(AgentDetection.installed(home: f.home, path: "") == [.claude])
    }

    /// `HOME` gilt (vorher las `Lotse hooks status` immer das echte Home); relativ oder leer: das Home des Kontos.
    @Test func userHomeFollowsHOME() {
        #expect(AgentDetection.userHome(environment: ["HOME": "/tmp/irgendwo/"]).path == "/tmp/irgendwo")
        let account = FileManager.default.homeDirectoryForCurrentUser
        #expect(AgentDetection.userHome(environment: [:]) == account)
        #expect(AgentDetection.userHome(environment: ["HOME": ""]) == account)
        #expect(AgentDetection.userHome(environment: ["HOME": "relativ"]) == account)
    }

    /// Der eingetragene Befehl läuft in sh ohne Fehler, auch wenn Lotse fehlt (ein Hook darf nie scheitern).
    @Test func commandNeverFails() throws {
        let f = try fixture(lotse: "/nirgends/Lotse"); defer { try? FileManager.default.removeItem(at: f.root) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", f.installer.command(.claude, state: "done")]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        #expect(out.fileHandleForReading.readDataToEndOfFile().isEmpty)
    }
}
