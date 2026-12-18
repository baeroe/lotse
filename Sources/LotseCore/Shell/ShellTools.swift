import Foundation

/// Werkzeug `shell` (Freiheit-Design B2): ein zsh-Befehl in der Sandbox (`ShellSandbox`), gestartet über denselben Runner wie
/// Skript-Tools (`ProcessScriptRunner`: posix_spawn, eigene Prozessgruppe, Zeitlimit, begrenzte Ausgabe). `/bin/zsh -f`: keine
/// Startdateien des Nutzers (dort stehen oft Tokens). Arbeitsordner und `TMPDIR` sind das Scratchpad; Umgebung nur PATH,
/// HOME, LANG/LC_ALL, TMPDIR, `LOTSE_SCRATCH`. Nur angeboten, wenn eingeschaltet (`Settings.shell`). Das Ergebnis ist immer
/// Fremdinhalt (Dateien, Webseiten), Lotses Hinweise stehen dahinter.
public struct ShellTools: ToolProvider {
    public static let name = "shell"
    public static let timeout = 60
    /// Längster Befehl (Zeichen).
    public static let maxCommand = 8192

    private let scratch: Scratchpad
    private let home: String
    private let secrets: SecretPaths
    private let runner: any ScriptRunning
    private let environment: ScriptEnvironment
    private let enabled: @Sendable () -> Bool
    private let trace: TraceLog?

    public init(scratch: Scratchpad, home: String, secrets: SecretPaths, runner: any ScriptRunning, environment: ScriptEnvironment,
                enabled: @escaping @Sendable () -> Bool, trace: TraceLog? = nil) {
        self.scratch = scratch; self.home = home; self.secrets = secrets; self.runner = runner
        self.environment = environment; self.enabled = enabled; self.trace = trace
    }

    public static let description = "Runs a zsh command on this Mac in a sandbox and returns its output. It may read files anywhere except secrets (SSH keys, tokens, passwords). Its working folder is the scratchpad ($LOTSE_SCRATCH, screenshots are kept there): write there freely. Outside it nothing can be deleted or overwritten. Set write to true to create new files in ~/Desktop, ~/Downloads or ~/Documents (new files only; build them in the scratchpad, then cp). Set network to true when the command needs the internet (curl, downloads). It cannot open apps or control them."

    public func specs() async -> [ToolSpec] {
        guard enabled() else { return [] }
        return [ToolSpec(name: Self.name, description: Self.description, parameters: .object([
            "type": .string("object"),
            "properties": .object([
                "command": .object(["type": .string("string"), "description": .string("The zsh command line.")]),
                "network": .object(["type": .string("boolean"), "description": .string("Allow internet access. Default false.")]),
                "write": .object(["type": .string("boolean"),
                                  "description": .string("Allow creating new files in ~/Desktop, ~/Downloads, ~/Documents. Default false.")]),
            ]),
            "required": .array([.string("command")]),
        ]))]
    }

    /// Befehl und Flags aus den Argumenten; Fehler als Text fürs Modell.
    /// Zugriff eines gültigen Aufrufs (für den Prüfstand: lesend/schreibend je Aufruf wie im `ToolExecutor`); nil = ungültig.
    public static func access(_ arguments: JSONValue) -> ShellAccess? {
        if case .success(let r) = parse(arguments) { r.access } else { nil }
    }

    static func parse(_ arguments: JSONValue) -> Result<(command: String, access: ShellAccess), ScriptToolFailure> {
        guard case .object(let o) = arguments else { return .failure(.init(ToolError.notAnObject(name, got: arguments))) }
        var problems: [ToolError.Problem] = o.keys.filter { !["command", "network", "write"].contains($0) }.sorted()
            .map { .unknown($0, allowed: ["command", "network", "write"]) }
        var command = ""
        switch o["command"] {
        case nil, .null?: problems.append(.missing("command", "the zsh command line"))
        case .string(let s)?:
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { problems.append(.other("command", "is empty")) }
            else if s.contains("\0") { problems.append(.other("command", "contains a null character")) }
            else if s.count > maxCommand { problems.append(.other("command", "is too long (at most \(maxCommand) characters)")) }
            command = s
        case let v?: problems.append(.type("command", "text", got: v))
        }
        func flag(_ key: String) -> Bool {
            switch o[key] {
            case nil, .null?: return false
            case .bool(let b)?: return b
            case let v?: problems.append(.type(key, "true or false", got: v)); return false
            }
        }
        let access = ShellAccess(network: flag("network"), write: flag("write"))
        guard problems.isEmpty else { return .failure(.init(ToolError.invalidArguments(name, problems))) }
        return .success((command, access))
    }

    public func describe(_ call: ToolCall) async -> ActionDescription {
        switch Self.parse(call.arguments) {
        case .failure(let f): return ActionDescription(kind: .invalid, summary: f.modelText)
        case .success(let (command, access)):
            var lines = command.split(separator: "\n", omittingEmptySubsequences: false).map { ChangeText.visible(String($0)) }
            // Mit Internet: genannte Dateien mit Größe und die Hosts als Ziel (B3, nur Anzeige).
            if access.network {
                let hosts = FileMentions.hosts(inCommand: command)
                lines += FileMentions.lines(FileMentions.files(inCommand: command, home: home, base: scratch.path),
                                            target: hosts.isEmpty ? L("Internet") : hosts.joined(separator: ", "))
            }
            let shown = lines.joined(separator: "\n")
            let title = access.network ? L("Befehl mit Internet ausführen") : access.write ? L("Befehl ausführen, legt Dateien an") : L("Befehl ausführen")
            return ActionDescription(kind: .shell, summary: L("Befehl: %@", ForeignText.line(command, limit: 80)), text: shown,
                                     title: title, shell: access, readOnly: access.isPure)
        }
    }

    public func probe(_ name: String) async -> ActionDescription {
        ActionDescription(kind: .shell, summary: L("Befehl ausführen"), shell: ShellAccess(network: true, write: true), readOnly: false)
    }

    public func run(_ call: ToolCall) async -> ToolResult {
        guard call.name == Self.name, enabled() else { return .error(ToolError.unknownTool(call.name, offered: [])) }
        let (command, access): (String, ShellAccess)
        switch Self.parse(call.arguments) {
        case .failure(let f): return .error(f.modelText)
        case .success(let r): (command, access) = r
        }
        guard ShellSandbox.available else {
            return .error("The shell is not available on this Mac (sandbox-exec is missing). Nothing was run. Do not retry.")
        }
        do { try scratch.prepare() } catch {
            return .error("The scratchpad cannot be created. Nothing was run. Do not retry; tell the user.")
        }
        let dir = scratch.path
        let sandbox = ShellSandbox(scratch: dir, home: home, secrets: secrets)
        let locale = ScriptEnvironment.locale(await environment.language())
        let env = ["PATH": environment.path, "HOME": environment.home, "LANG": locale, "LC_ALL": locale, "TMPDIR": dir + "/",
                   "LOTSE_SCRATCH": dir]
        let request = ScriptRequest(executable: ShellSandbox.executable, directory: dir,
                                    arguments: ["-p", sandbox.profile(access), "/bin/zsh", "-f", "-c", command],
                                    environment: env, timeout: .seconds(Self.timeout))
        switch await runner.run(request) {
        case .failure(let f):
            await trace?.script(name: Self.name, exit: nil, ms: 0, status: "notStarted", stdoutBytes: 0, stderrBytes: 0)
            return .error(f.modelText)
        case .success(let o):
            await trace?.script(name: Self.name, exit: o.exitCode.map(Int.init), ms: o.milliseconds, status: ScriptTools.traceStatus(o.status),
                                stdoutBytes: o.stdoutBytes, stderrBytes: o.stderrBytes)
            return Self.result(o, access: access)
        }
    }

    /// Ergebnis fürs Modell: Ausgabe (fremd, gerahmt im `ToolExecutor`), Exit-Code und Hinweise als `note` dahinter.
    static func result(_ o: ScriptOutput, access: ShellAccess) -> ToolResult {
        func cut(_ text: String, truncated: Bool, total: Int) -> String {
            truncated ? text + "\n[Truncated: the first \(SkillCatalog.size(text.utf8.count)) of \(SkillCatalog.size(total)).]" : text
        }
        let stdout = cut(o.stdout.trimmingCharacters(in: .whitespacesAndNewlines), truncated: o.stdoutTruncated, total: o.stdoutBytes)
        let stderr = cut(o.stderr.trimmingCharacters(in: .whitespacesAndNewlines), truncated: o.stderrTruncated, total: o.stderrBytes)
        let output = [stdout, stderr.isEmpty ? "" : "[stderr]\n" + stderr].filter { !$0.isEmpty }.joined(separator: "\n")
        switch o.status {
        case .exited(0):
            return output.isEmpty ? ToolResult(text: "(No output.)", isObservation: true)
                : ToolResult(text: output, isObservation: true, foreignText: true)
        case .exited(let code):
            return ToolResult(text: output, isError: true, isObservation: true, foreignText: true,
                              note: ["Exit code \(code)." + (output.isEmpty ? " No output." : ""), hint(stderr, access)].compactMap { $0 }.joined(separator: " "))
        case .signaled(let n):
            return ToolResult(text: output, isError: true, isObservation: true, foreignText: true, note: "The command was ended by signal \(n).")
        case .timedOut:
            return ToolResult(text: output, isError: true, isObservation: true, foreignText: true,
                              note: "The command exceeded \(timeout) s and was stopped. Do not repeat it unchanged.")
        case .cancelled:
            return ToolResult(text: "Cancelled.", isError: true, isObservation: true)
        }
    }

    /// Hinweis zu einer Grenze der Sandbox, wenn der Fehlertext danach aussieht.
    static func hint(_ stderr: String, _ access: ShellAccess) -> String? {
        let s = stderr.lowercased()
        let network = ["could not resolve host", "nodename nor servname", "network is unreachable", "temporary failure in name resolution",
                       "name or service not known", "failed to connect"].contains { s.contains($0) }
        if network, !access.network { return "There is no internet without network: true." }
        guard s.contains("operation not permitted") else { return nil }
        return "The sandbox blocked it: outside the scratchpad nothing can be deleted or overwritten, new files only in ~/Desktop, "
            + "~/Downloads, ~/Documents with write: true, and protected places (SSH keys, tokens, passwords) cannot be read. "
            + "Do not try to get around it."
    }
}
