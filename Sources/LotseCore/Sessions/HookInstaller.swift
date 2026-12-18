import Foundation

/// Agenten, für die Lotse Hooks einrichten kann (Design-Nachtrag Leitstelle: nur Claude Code).
public enum HookAgent: String, CaseIterable, Sendable, Identifiable {
    case claude
    public var id: String { rawValue }

    public var title: String { "Claude Code" }
}

/// Hooks für Claude Code einrichten und entfernen. Arbeitet immer auf dem übergebenen Home-Ordner (Tests: Temp-
/// Ordner), sichert jede fremde Datei vor einer Änderung, ändert nichts, wenn schon alles stimmt, und entfernt nur eigene Einträge
/// (Marke `lotse-session-hook`, auch die alten `Lotse session`-Einträge). Eine unlesbare oder kaputte Datei wird nie beschrieben.
public struct HookInstaller: Sendable {
    public static let marker = "lotse-session-hook"
    /// Zeitlimit aller Hooks außer `PermissionRequest` (der hält bis `ClaudeHookCommand.hookTimeout`).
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
        /// Hinweise (englisch und in der Oberflächensprache).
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

    public func configDirectory(_ agent: HookAgent) -> URL { home.appendingPathComponent(".claude", isDirectory: true) }

    public func file(_ agent: HookAgent) -> URL { configDirectory(agent).appendingPathComponent("settings.json") }

    /// Ereignisse mit Zeitlimit (Design-Nachtrag Leitstelle, Abschnitt 2).
    static func events(_ agent: HookAgent) -> [(event: String, timeout: Int)] {
        ClaudeHookEvent.Name.allCases.map { ($0.rawValue, $0 == .permissionRequest ? ClaudeHookCommand.hookTimeout : timeout) }
    }

    /// Einfache Anführungszeichen für POSIX-sh.
    static func shellQuoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// Befehl für ein Ereignis: läuft nie fehl (Exit 2 hieße bei `Stop` „weiterarbeiten“); stdout ist nur die Antwort von Lotse,
    /// stderr geht weg. Fehlt Lotse, gibt `PermissionRequest` `{}` aus (keine Entscheidung).
    public func command(_ agent: HookAgent, event: String) -> String {
        let bin = Self.shellQuoted(lotse)
        let fallback = event == ClaudeHookEvent.Name.permissionRequest.rawValue ? "echo '{}'" : "true"
        return "if [ -x \(bin) ]; then \(bin) hook claude --event \(event) 2>/dev/null; else \(fallback); fi # \(Self.marker)"
    }

    // MARK: Status

    public func state(_ agent: HookAgent) -> State {
        let f = file(agent)
        guard configDirectory(agent).isExistingDirectory else { return State(agent: agent, status: .missing, file: f, notes: []) }
        let status: Status
        switch readJSON(f) {
        case .failure(let e): status = .broken(e.localized)
        case .success(let root):
            let ours = Self.ownCommands(root)
            let wanted = Set(Self.events(agent).map { "\($0.event)||\(command(agent, event: $0.event))|\($0.timeout)" })
            status = ours.isEmpty ? .off : (ours == wanted ? .on : .outdated)
        }
        return State(agent: agent, status: status, file: f, notes: [])
    }

    // MARK: Einrichten, Entfernen

    public func install(_ agent: HookAgent) throws(HomeEditor.Failure) -> Outcome {
        guard configDirectory(agent).isExistingDirectory else {
            throw .text("%@ ist auf diesem Mac nicht eingerichtet (%@ fehlt).", agent.title, Self.tilde(configDirectory(agent).path, home: home.path))
        }
        let f = file(agent)
        let root = try readJSON(f).get()
        var next = Self.removingOwn(root)
        var hooks = next["hooks"]?.objectValue ?? [:]
        for e in Self.events(agent) {
            let group: [String: JSONValue] = ["hooks": .array([.object([
                "type": .string("command"), "command": .string(command(agent, event: e.event)), "timeout": .number(Double(e.timeout)),
            ])])]
            hooks[e.event] = .array((hooks[e.event]?.arrayValue ?? []) + [.object(group)])
        }
        next["hooks"] = .object(hooks)
        return try store(.object(next), over: root, to: f, agent: agent)
    }

    public func uninstall(_ agent: HookAgent) throws(HomeEditor.Failure) -> Outcome {
        let f = file(agent)
        guard FileManager.default.fileExists(atPath: f.path) else { return .unchanged }
        let root = try readJSON(f).get()
        return try store(.object(Self.removingOwn(root)), over: root, to: f, agent: agent)
    }

    // MARK: JSON

    /// Befehle der eigenen Einträge als „Ereignis|Matcher|Befehl“.
    static func ownCommands(_ root: [String: JSONValue]) -> Set<String> {
        var out = Set<String>()
        for (event, groups) in root["hooks"]?.objectValue ?? [:] {
            for g in groups.arrayValue ?? [] {
                for h in g["hooks"]?.arrayValue ?? [] {
                    if let c = h["command"]?.stringValue, c.contains(marker) {
                        let t = h["timeout"]?.doubleValue.map { String(Int($0)) } ?? ""
                        out.insert("\(event)|\(g["matcher"]?.stringValue ?? "")|\(c)|\(t)")
                    }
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

    static func tilde(_ path: String, home: String) -> String { AgentSession.displayFolder(path, home: home) }
}

extension URL {
    var isExistingDirectory: Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
    }
}

/// Installierter Agent fürs Onboarding und den Reiter: Konfigurationsordner `~/.claude` oder Befehl `claude` im PATH.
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
            let config = home.appendingPathComponent(".\(agent.rawValue)", isDirectory: true)
            return config.isExistingDirectory || dirs.contains { FileManager.default.isExecutableFile(atPath: "\($0)/\(agent.rawValue)") }
        }
    }
}

/// `Lotse hooks install|uninstall|status [agent]`: englische Ausgabe.
public enum HooksCommand {
    public static let usage = """
        Usage: Lotse hooks install <agent> | uninstall <agent> | status [<agent>]
        Agents: claude (Claude Code, ~/.claude/settings.json).
        The hooks call `Lotse session` so Lotse knows when an agent works, waits for you or is done. Before every change the old
        file is copied to ~/.lotse/backups/hooks; uninstall removes only Lotse's own entries.

        """

    public static func run(_ args: [String], installer: HookInstaller) -> NotifyCommand.Output {
        if args.isEmpty || args == ["--help"] || args == ["-h"] { return NotifyCommand.Output(stdout: usage, code: args.isEmpty ? 2 : 0) }
        func fail(_ why: String) -> NotifyCommand.Output { NotifyCommand.Output(stderr: "\(why)\n\(usage)", code: 2) }
        guard args.count <= 2 else { return fail("Too many arguments.") }
        let agent = args.count == 2 ? HookAgent(rawValue: args[1]) : nil
        if args.count == 2, agent == nil { return fail("Unknown agent \(String(args[1].prefix(40))) (claude).") }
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
            guard let agent else { return fail("\(args[0]) needs an agent (claude).") }
            do {
                let outcome = try args[0] == "install" ? installer.install(agent) : installer.uninstall(agent)
                switch outcome {
                case .unchanged:
                    return NotifyCommand.Output(stdout: "\(agent.rawValue): nothing to change.\n")
                case .changed(let backup):
                    let saved = backup.map { " Backup: \(HookInstaller.tilde($0.path, home: installer.home.path))." } ?? ""
                    let done = args[0] == "install" ? "hooks installed" : "hooks removed"
                    return NotifyCommand.Output(stdout: "\(agent.rawValue): \(done) in \(HookInstaller.tilde(installer.file(agent).path, home: installer.home.path)).\(saved)\n")
                }
            } catch {
                return NotifyCommand.Output(stderr: "\(agent.rawValue): \(error.message)\n", code: 1)
            }
        default:
            return fail("Unknown command \(String(args[0].prefix(40))).")
        }
    }
}
