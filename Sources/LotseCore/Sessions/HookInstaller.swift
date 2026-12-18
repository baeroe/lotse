import Foundation

/// Agenten, für die Lotse Hooks einrichten kann (Design-Nachtrag Sitzungen, Abschnitt 3).
public enum HookAgent: String, CaseIterable, Sendable, Identifiable {
    case claude, codex, pi
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .pi: "pi"
        }
    }
}

/// Hooks für Claude Code, Codex und pi einrichten und entfernen. Arbeitet immer auf dem übergebenen Home-Ordner (Tests: Temp-
/// Ordner), sichert jede fremde Datei vor einer Änderung, ändert nichts, wenn schon alles stimmt, und entfernt nur eigene Einträge
/// (Marke `lotse-session-hook`). Eine unlesbare oder kaputte Datei wird nie beschrieben.
public struct HookInstaller: Sendable {
    public static let marker = "lotse-session-hook"
    public static let timeout = 10

    public enum Status: Equatable, Sendable {
        /// Agent nicht gefunden (kein Konfigurationsordner).
        case missing
        case off
        case on
        /// Eigene Einträge, aber nicht die aktuellen (anderer Lotse-Pfad, ältere Fassung): „Einrichten“ ersetzt sie.
        case outdated
        /// Datei nicht lesbar oder ungültig, oder eine fremde Datei am eigenen Platz: wird nicht angefasst.
        case broken(String)
    }

    public struct State: Equatable, Sendable {
        public var agent: HookAgent
        public var status: Status
        /// Die Datei, die Lotse ändert.
        public var file: URL
        /// Hinweise (englisch und in der Oberflächensprache), z. B. Codex mit abgeschalteten Hooks.
        public var notes: [HomeEditor.Failure]

        public init(agent: HookAgent, status: Status, file: URL, notes: [HomeEditor.Failure] = []) {
            self.agent = agent; self.status = status; self.file = file; self.notes = notes
        }
    }

    public enum Outcome: Equatable, Sendable {
        case changed(backup: URL?)
        case unchanged
    }

    /// Home des Nutzers (Tests: Temp-Ordner).
    public let home: URL
    /// Ordner für Sicherungen (`~/.lotse/backups/hooks`).
    public let backups: URL
    /// Pfad des Lotse-Binarys, den die Hooks aufrufen.
    public let lotse: String
    let now: @Sendable () -> Date

    public init(home: URL, backups: URL, lotse: String, now: @escaping @Sendable () -> Date = { Date() }) {
        self.home = home; self.backups = backups; self.lotse = lotse; self.now = now
    }

    public static func backups(in lotseHome: LotseHome) -> URL {
        lotseHome.root.appendingPathComponent("backups/hooks", isDirectory: true)
    }

    // MARK: Orte

    public func configDirectory(_ agent: HookAgent) -> URL {
        switch agent {
        case .claude: home.appendingPathComponent(".claude", isDirectory: true)
        case .codex: home.appendingPathComponent(".codex", isDirectory: true)
        case .pi: home.appendingPathComponent(".pi/agent", isDirectory: true)
        }
    }

    public func file(_ agent: HookAgent) -> URL {
        switch agent {
        case .claude: configDirectory(agent).appendingPathComponent("settings.json")
        case .codex: configDirectory(agent).appendingPathComponent("hooks.json")
        case .pi: configDirectory(agent).appendingPathComponent("extensions/lotse-session.ts")
        }
    }

    /// Ereignis → (Matcher, Zustand) je Agent mit JSON-Hooks.
    static func events(_ agent: HookAgent) -> [(event: String, matcher: String?, state: String)] {
        switch agent {
        case .claude:
            [("SessionStart", nil, "idle"), ("UserPromptSubmit", nil, "working"), ("PostToolUse", nil, "working"),
             ("Notification", "permission_prompt|elicitation_dialog", "waiting"), ("Stop", nil, "done"), ("SessionEnd", nil, "ended")]
        case .codex:
            [("SessionStart", nil, "idle"), ("UserPromptSubmit", nil, "working"), ("PostToolUse", nil, "working"),
             ("PermissionRequest", nil, "waiting"), ("Stop", nil, "done"), ("SessionEnd", nil, "ended")]
        case .pi:
            []
        }
    }

    /// Einfache Anführungszeichen für POSIX-sh.
    static func shellQuoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// Befehl für ein Ereignis: läuft nie fehl, schreibt nichts (Exit 2 hieße bei `Stop` „weiterarbeiten“); `$PPID` ist der Agent.
    public func command(_ agent: HookAgent, state: String) -> String {
        let bin = Self.shellQuoted(lotse)
        return "[ -x \(bin) ] && \(bin) session --agent \(agent.rawValue) --state \(state) --pid \"$PPID\" --hook-input >/dev/null 2>&1 || true # \(Self.marker)"
    }

    // MARK: Status

    public func state(_ agent: HookAgent) -> State {
        let f = file(agent)
        var notes: [HomeEditor.Failure] = []
        if agent == .codex, configDirectory(agent).isExistingDirectory {
            if Self.codexHooksDisabled(try? String(contentsOf: configDirectory(agent).appendingPathComponent("config.toml"), encoding: .utf8)) {
                notes.append(.text("In ~/.codex/config.toml sind Hooks abgeschaltet (hooks = false unter [features])."))
            }
            notes.append(.text("Codex fragt einmal unter /hooks, ob es neuen Hooks vertrauen soll."))
        }
        guard configDirectory(agent).isExistingDirectory else { return State(agent: agent, status: .missing, file: f, notes: []) }
        let status: Status
        switch agent {
        case .claude, .codex:
            switch readJSON(f) {
            case .failure(let e): status = .broken(e.localized)
            case .success(let root):
                let ours = Self.ownCommands(root)
                let wanted = Set(Self.events(agent).map { "\($0.event)|\($0.matcher ?? "")|\(command(agent, state: $0.state))" })
                status = ours.isEmpty ? .off : (ours == wanted ? .on : .outdated)
            }
        case .pi:
            switch readText(f) {
            case .failure(let e): status = .broken(e.localized)
            case .success(nil): status = .off
            case .success(let text?):
                if !text.hasPrefix("// \(Self.marker)") {
                    status = .broken(L("Am Platz liegt eine fremde Datei %@; Lotse ändert sie nicht.", f.lastPathComponent))
                } else {
                    status = text == piExtension() ? .on : .outdated
                }
            }
        }
        return State(agent: agent, status: status, file: f, notes: notes)
    }

    // MARK: Einrichten, Entfernen

    public func install(_ agent: HookAgent) throws(HomeEditor.Failure) -> Outcome {
        guard configDirectory(agent).isExistingDirectory else {
            throw .text("%@ ist auf diesem Mac nicht eingerichtet (%@ fehlt).", agent.title, Self.tilde(configDirectory(agent).path, home: home.path))
        }
        switch agent {
        case .claude, .codex:
            let f = file(agent)
            let root = try readJSON(f).get()
            var next = Self.removingOwn(root)
            var hooks = next["hooks"]?.objectValue ?? [:]
            for e in Self.events(agent) {
                var group: [String: JSONValue] = ["hooks": .array([.object([
                    "type": .string("command"), "command": .string(command(agent, state: e.state)), "timeout": .number(Double(Self.timeout)),
                ])])]
                if let m = e.matcher { group["matcher"] = .string(m) }
                hooks[e.event] = .array((hooks[e.event]?.arrayValue ?? []) + [.object(group)])
            }
            next["hooks"] = .object(hooks)
            return try store(.object(next), over: root, to: f, agent: agent)
        case .pi:
            let f = file(agent)
            let old = try readText(f).get()
            if let old, !old.hasPrefix("// \(Self.marker)") {
                throw .text("Am Platz liegt eine fremde Datei %@; Lotse ändert sie nicht.", f.lastPathComponent)
            }
            let text = piExtension()
            if old == text { return .unchanged }
            let backup = try old.map { _ throws(HomeEditor.Failure) in try self.backup(f, agent: agent) }
            try Self.replace(f, with: Data(text.utf8), mode: 0o644)
            return .changed(backup: backup)
        }
    }

    public func uninstall(_ agent: HookAgent) throws(HomeEditor.Failure) -> Outcome {
        let f = file(agent)
        switch agent {
        case .claude, .codex:
            guard FileManager.default.fileExists(atPath: f.path) else { return .unchanged }
            let root = try readJSON(f).get()
            return try store(.object(Self.removingOwn(root)), over: root, to: f, agent: agent)
        case .pi:
            guard let old = try readText(f).get() else { return .unchanged }
            guard old.hasPrefix("// \(Self.marker)") else {
                throw .text("Am Platz liegt eine fremde Datei %@; Lotse ändert sie nicht.", f.lastPathComponent)
            }
            let backup = try backup(f, agent: agent)
            guard unlink(f.path) == 0 else { throw .text("%@ ließ sich nicht entfernen: %@", f.lastPathComponent, String(cString: strerror(errno))) }
            return .changed(backup: backup)
        }
    }

    // MARK: JSON

    /// Befehle der eigenen Einträge als „Ereignis|Matcher|Befehl“.
    static func ownCommands(_ root: [String: JSONValue]) -> Set<String> {
        var out = Set<String>()
        for (event, groups) in root["hooks"]?.objectValue ?? [:] {
            for g in groups.arrayValue ?? [] {
                for h in g["hooks"]?.arrayValue ?? [] {
                    if let c = h["command"]?.stringValue, c.contains(marker) { out.insert("\(event)|\(g["matcher"]?.stringValue ?? "")|\(c)") }
                }
            }
        }
        return out
    }

    /// Ohne eigene Handler; leer gewordene Gruppen und Ereignisse fallen weg, alles Fremde bleibt, wie es ist.
    static func removingOwn(_ root: [String: JSONValue]) -> [String: JSONValue] {
        guard let hooks = root["hooks"]?.objectValue else { return root }
        var out = root
        var next: [String: JSONValue] = [:]
        for (event, value) in hooks {
            guard let groups = value.arrayValue else { next[event] = value; continue }
            let kept = groups.compactMap { g -> JSONValue? in
                guard case .object(var o) = g, let handlers = o["hooks"]?.arrayValue else { return g }
                let rest = handlers.filter { !($0["command"]?.stringValue?.contains(marker) ?? false) }
                if rest.count == handlers.count { return g }
                if rest.isEmpty { return nil }
                o["hooks"] = .array(rest)
                return .object(o)
            }
            if !kept.isEmpty || groups.isEmpty { next[event] = .array(kept) }
        }
        out["hooks"] = .object(next)
        if next.isEmpty, hooks.values.contains(where: { _ in true }) { out["hooks"] = nil }
        return out
    }

    private func store(_ value: JSONValue, over old: [String: JSONValue], to f: URL, agent: HookAgent) throws(HomeEditor.Failure) -> Outcome {
        if value == .object(old) { return .unchanged }
        let exists = FileManager.default.fileExists(atPath: f.path)
        let backup = exists ? try backup(f, agent: agent) : nil
        guard let data = try? value.encoded(pretty: true) else { throw .text("JSON ließ sich nicht schreiben.") }
        try Self.replace(f, with: data + Data([10]), mode: 0o600)
        return .changed(backup: backup)
    }

    /// Objekt aus der Datei; fehlt sie, ein leeres. Nicht lesbar, kein UTF-8/JSON oder kein Objekt → Fehler (nie überschreiben).
    func readJSON(_ f: URL) -> Result<[String: JSONValue], HomeEditor.Failure> {
        switch readText(f) {
        case .failure(let e): return .failure(e)
        case .success(nil): return .success([:])
        case .success(let text?):
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .success([:]) }
            guard case .object(let o)? = try? JSONValue.parse(Data(text.utf8)) else {
                return .failure(.text("%@ ist kein gültiges JSON-Objekt; Lotse ändert die Datei nicht.", Self.tilde(f.path, home: home.path)))
            }
            return .success(o)
        }
    }

    /// Text der Datei; nil, wenn es sie nicht gibt. Höchstens 1 MB, nur eine reguläre Datei (eine Verknüpfung darauf zählt).
    func readText(_ f: URL) -> Result<String?, HomeEditor.Failure> {
        var st = stat()
        guard stat(f.path, &st) == 0 else {
            return errno == ENOENT ? .success(nil) : .failure(.text("%@ ist nicht lesbar.", Self.tilde(f.path, home: home.path)))
        }
        guard st.st_mode & S_IFMT == S_IFREG, st.st_size <= 1 << 20, let data = FileManager.default.contents(atPath: f.path),
              let text = String(data: data, encoding: .utf8) else {
            return .failure(.text("%@ ist nicht lesbar.", Self.tilde(f.path, home: home.path)))
        }
        return .success(text)
    }

    /// Kopie nach `backups/<agent>-<JJJJMMTT-HHMMSS>-<datei>` (nie überschrieben, sonst `-2`, `-3` …).
    func backup(_ f: URL, agent: HookAgent) throws(HomeEditor.Failure) -> URL {
        do { try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } catch {
            throw .text("Sicherung nicht möglich: %@", error.localizedDescription)
        }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        let base = "\(agent.rawValue)-\(fmt.string(from: now()))-\(f.lastPathComponent)"
        for n in 1...99 {
            let target = backups.appendingPathComponent(n == 1 ? base : "\(base)-\(n)")
            if FileManager.default.fileExists(atPath: target.path) { continue }
            do {
                try FileManager.default.copyItem(at: f.resolvingSymlinksInPath(), to: target)
                return target
            } catch {
                throw .text("Sicherung nicht möglich: %@", error.localizedDescription)
            }
        }
        throw .text("Sicherung nicht möglich: %@", "too many")
    }

    /// Daneben schreiben und umbenennen; Rechte der alten Datei bleiben. Eine Verknüpfung (Dotfiles) bleibt, ihr Ziel wird ersetzt.
    static func replace(_ f: URL, with data: Data, mode newMode: mode_t) throws(HomeEditor.Failure) {
        let target = f.resolvingSymlinksInPath()
        let dir = target.deletingLastPathComponent()
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) } catch {
            throw .text("%@ ließ sich nicht schreiben: %@", target.lastPathComponent, error.localizedDescription)
        }
        var st = stat()
        let mode = stat(target.path, &st) == 0 ? st.st_mode & 0o777 : newMode
        let temp = dir.appendingPathComponent(".\(target.lastPathComponent).lotse-\(UUID().uuidString.prefix(8))")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard fd >= 0 else { throw .text("%@ ließ sich nicht schreiben: %@", target.lastPathComponent, String(cString: strerror(errno))) }
        let written = data.withUnsafeBytes { write(fd, $0.baseAddress, data.count) }
        fchmod(fd, mode)
        close(fd)
        guard written == data.count, rename(temp.path, target.path) == 0 else {
            let why = String(cString: strerror(errno))
            unlink(temp.path)
            throw .text("%@ ließ sich nicht schreiben: %@", target.lastPathComponent, why)
        }
    }

    // MARK: Codex, pi

    /// `hooks = false` (oder `codex_hooks = false`) unter `[features]`.
    static func codexHooksDisabled(_ toml: String?) -> Bool {
        guard let toml else { return false }
        var inFeatures = false
        for raw in toml.split(whereSeparator: \.isNewline) {
            let line = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init)?
                .trimmingCharacters(in: .whitespaces) ?? ""
            if line.hasPrefix("[") { inFeatures = line == "[features]"; continue }
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, parts[1] == "false" {
                if inFeatures, ["hooks", "codex_hooks"].contains(parts[0]) { return true }
                if !inFeatures, ["features.hooks", "features.codex_hooks"].contains(parts[0]) { return true }
            }
        }
        return false
    }

    /// Erweiterung für pi: ruft Lotse ohne Shell (`execFile`), Meldungen nacheinander.
    public func piExtension() -> String {
        let bin = String(decoding: (try? JSONValue.string(lotse).encoded()) ?? Data("\"\"".utf8), as: UTF8.self)
        return """
            // \(Self.marker)
            // Installed by Lotse (`Lotse hooks install pi`); `Lotse hooks uninstall pi` removes it. Tells Lotse what pi is doing.
            // @ts-nocheck
            import { execFile } from "node:child_process";

            const LOTSE = \(bin);
            let id: string | undefined;
            let queue = Promise.resolve();

            function send(state: string, ctx: any): void {
              try {
                const sid = ctx?.sessionManager?.getSessionId?.();
                if (typeof sid === "string" && /^[A-Za-z0-9._:-]{1,128}$/.test(sid)) id = sid;
              } catch {}
              const args = ["session", "--agent", "pi", "--state", state, "--pid", String(process.pid), "--cwd", process.cwd()];
              if (id) args.push("--id", id);
              queue = queue.then(() => new Promise((resolve) => {
                try {
                  execFile(LOTSE, args, { timeout: 5000 }, () => resolve(undefined));
                } catch {
                  resolve(undefined);
                }
              }));
            }

            export default function (pi) {
              let root = false;
              pi.on("session_start", (_event, ctx) => {
                if (ctx?.mode !== "tui") return;
                root = true;
                send(ctx?.isIdle?.() === false ? "working" : "idle", ctx);
              });
              pi.on("agent_start", (_event, ctx) => { if (root) send("working", ctx); });
              pi.on("agent_settled", (_event, ctx) => { if (root && ctx?.isIdle?.() === true) send("done", ctx); });
              try { pi.on("session_shutdown", (_event, ctx) => { if (root) send("ended", ctx); }); } catch {}
            }

            """
    }

    static func tilde(_ path: String, home: String) -> String { AgentSession.displayFolder(path, home: home) }
}

extension URL {
    var isExistingDirectory: Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
    }
}

/// Installierte Agenten fürs Onboarding und den Reiter: Konfigurationsordner (`~/.claude`, `~/.codex`, `~/.pi`) oder Befehl im PATH.
public enum AgentDetection {
    /// Home des Nutzers für Hooks und Erkennung: ein gesetztes, absolutes `HOME` gilt (Tests, `HOME=… Lotse hooks status`),
    /// sonst das Home des Kontos. `FileManager.homeDirectoryForCurrentUser` allein liest `HOME` nicht.
    public static func userHome(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let home = environment["HOME"], home.hasPrefix("/") {
            return URL(fileURLWithPath: home, isDirectory: true).standardizedFileURL
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    public static func installed(home: URL, path: String) -> [HookAgent] {
        let dirs = path.split(separator: ":").map(String.init).filter { !$0.isEmpty }
        return HookAgent.allCases.filter { agent in
            let config = home.appendingPathComponent(agent == .pi ? ".pi" : ".\(agent.rawValue)", isDirectory: true)
            return config.isExistingDirectory || dirs.contains { FileManager.default.isExecutableFile(atPath: "\($0)/\(agent.rawValue)") }
        }
    }
}

/// `Lotse hooks install|uninstall|status [agent]`: englische Ausgabe.
public enum HooksCommand {
    public static let usage = """
        Usage: Lotse hooks install <agent> | uninstall <agent> | status [<agent>]
        Agents: claude (Claude Code, ~/.claude/settings.json), codex (~/.codex/hooks.json), pi (~/.pi/agent/extensions/lotse-session.ts).
        The hooks call `Lotse session` so Lotse knows when an agent works, waits for you or is done. Before every change the old
        file is copied to ~/.lotse/backups/hooks; uninstall removes only Lotse's own entries.

        """

    public static func run(_ args: [String], installer: HookInstaller) -> NotifyCommand.Output {
        if args.isEmpty || args == ["--help"] || args == ["-h"] { return NotifyCommand.Output(stdout: usage, code: args.isEmpty ? 2 : 0) }
        func fail(_ why: String) -> NotifyCommand.Output { NotifyCommand.Output(stderr: "\(why)\n\(usage)", code: 2) }
        guard args.count <= 2 else { return fail("Too many arguments.") }
        let agent = args.count == 2 ? HookAgent(rawValue: args[1]) : nil
        if args.count == 2, agent == nil { return fail("Unknown agent \(String(args[1].prefix(40))) (claude, codex, pi).") }
        switch args[0] {
        case "status":
            let lines = (agent.map { [$0] } ?? HookAgent.allCases).map { a -> String in
                let s = installer.state(a)
                let status = switch s.status {
                case .missing: "not found"
                case .off: "off"
                case .on: "on"
                case .outdated: "outdated (run install again)"
                case .broken(let why): "cannot change: \(why)"
                }
                let notes = s.notes.map { "\n  note: \($0.message)" }.joined()
                return "\(a.rawValue): \(status) (\(HookInstaller.tilde(s.file.path, home: installer.home.path)))\(notes)"
            }
            return NotifyCommand.Output(stdout: lines.joined(separator: "\n") + "\n")
        case "install", "uninstall":
            guard let agent else { return fail("\(args[0]) needs an agent (claude, codex, pi).") }
            do {
                let outcome = try args[0] == "install" ? installer.install(agent) : installer.uninstall(agent)
                switch outcome {
                case .unchanged:
                    return NotifyCommand.Output(stdout: "\(agent.rawValue): nothing to change.\n")
                case .changed(let backup):
                    let saved = backup.map { " Backup: \(HookInstaller.tilde($0.path, home: installer.home.path))." } ?? ""
                    let done = args[0] == "install" ? "hooks installed" : "hooks removed"
                    let extra = agent == .codex && args[0] == "install" ? " Codex asks once in /hooks to trust them." : ""
                    return NotifyCommand.Output(stdout: "\(agent.rawValue): \(done) in \(HookInstaller.tilde(installer.file(agent).path, home: installer.home.path)).\(saved)\(extra)\n")
                }
            } catch {
                return NotifyCommand.Output(stderr: "\(agent.rawValue): \(error.message)\n", code: 1)
            }
        default:
            return fail("Unknown command \(String(args[0].prefix(40))).")
        }
    }
}
