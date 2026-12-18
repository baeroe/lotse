import Foundation
import os

/// Was Skripte von Lotse an Umgebung bekommen (sonst nichts: keine Secrets, keine Lotse-Variablen).
public struct ScriptEnvironment: Sendable {
    /// PATH wie in der Login-Shell (`ShellEnvironment`).
    public var path: String
    public var home: String
    /// Spracheinstellung (`Settings.language`, z. B. „de-DE“) für LANG und LC_ALL.
    public var language: @Sendable () async -> String

    public init(path: String, home: String, language: @escaping @Sendable () async -> String) {
        self.path = path; self.home = home; self.language = language
    }

    /// „de-DE“ → „de_DE.UTF-8“; ein reiner Sprachcode der Einstellung („de“) bekommt die Region wie die Spracherkennung.
    public static func locale(_ language: String) -> String {
        var language = language
        if let lang = AppLanguage(rawValue: language) { language = lang.speechLocale().identifier }
        let parts = language.split(whereSeparator: { $0 == "-" || $0 == "_" })
        guard let lang = parts.first, lang.count == 2 || lang.count == 3, lang.allSatisfy({ $0.isASCII && $0.isLetter }) else { return "en_US.UTF-8" }
        if parts.count > 1, let region = parts.last, region.count == 2, region.allSatisfy({ $0.isASCII && $0.isLetter }) {
            return "\(lang.lowercased())_\(region.uppercased()).UTF-8"
        }
        return "\(lang.lowercased()).UTF-8"
    }

    func variables(toolDirectory: String, arguments: [ResolvedArgument]) async -> [String: String] {
        let locale = Self.locale(await language())
        var env = ["PATH": path, "HOME": home, "LANG": locale, "LC_ALL": locale, "LOTSE_TOOL_DIR": toolDirectory]
        for a in arguments { env[a.argument.environmentName] = a.text }
        return env
    }
}

/// Eigene Skript-Tools als Werkzeuge (Toolkit-Design, „Eigene Tools“). Das Modell befüllt nur deklarierte Argumente; Lotse
/// prüft sie und startet das Skript direkt (`ScriptRunning`), Argumente als `--name wert` (boolean: `--name` oder weg) und als
/// `LOTSE_ARG_<NAME>`. Nur aktive Tools (`isActive`: bestätigt, unverändert, nicht abgeschaltet). Geprüft wird der einmal
/// aufgelöste Tool-Ordner, und genau aus ihm startet das Skript (eine umgebogene Verknüpfung dazwischen wirkt nicht); je
/// Aufruf wird der Ordner einmal gehasht, unmittelbar vor dem Start. Ergebnis ist Fremdinhalt. Kollidiert ein Name mit
/// einem eingebauten oder MCP-Werkzeug, heißt das
/// Skript-Tool `tool_<name>` (`yieldsNames`); Tool-Namen enthalten nie „_“, so ist das eindeutig.
public final class ScriptTools: ToolProvider {
    public static let collisionPrefix = "tool_"

    private let catalog: ToolCatalog
    private let runner: any ScriptRunning
    /// Name und aufgelöster Ordner: nicht abgeschaltet und dort genau der bestätigte Inhalt (hasht den Ordner).
    private let isActive: @Sendable (_ name: String, _ folder: URL) async -> Bool
    private let environment: ScriptEnvironment
    /// Sperrliste für Argumente vom Typ `file` (die anderen Pfad-Argumente prüft der `ToolExecutor`); nil = keine.
    private let secrets: SecretPaths?
    private let trace: TraceLog?
    /// Namen der anderen Werkzeuge beim letzten `specs` (für den Reiter: wer muss ausweichen).
    private let taken = OSAllocatedUnfairLock<Set<String>>(initialState: [])
    /// Namen, die das Modell beim letzten `specs` bekommen hat: nur sie werden angenommen (ohne erneut zu hashen).
    private let offered = OSAllocatedUnfairLock<Set<String>>(initialState: [])

    public init(catalog: ToolCatalog, runner: any ScriptRunning, environment: ScriptEnvironment, trace: TraceLog? = nil,
                secrets: SecretPaths? = nil, isActive: @escaping @Sendable (_ name: String, _ folder: URL) async -> Bool) {
        self.catalog = catalog
        self.secrets = secrets
        self.runner = runner
        self.environment = environment
        self.trace = trace
        self.isActive = isActive
    }

    public var yieldsNames: Bool { true }
    /// Namen der anderen Werkzeuge, wie sie zuletzt vergeben waren.
    public var reservedNames: Set<String> { taken.withLock { $0 } }

    /// Name im Modell: der Tool-Name, bei Belegung `tool_<name>`; nil, wenn auch der belegt ist.
    public static func exposedName(_ name: String, taken: Set<String>) -> String? {
        if !taken.contains(name) { return name }
        let prefixed = collisionPrefix + name
        return taken.contains(prefixed) ? nil : prefixed
    }

    public func specs() async -> [ToolSpec] { await specs(avoiding: reservedNames) }

    public func specs(avoiding taken: Set<String>) async -> [ToolSpec] {
        self.taken.withLock { $0 = taken }
        var out: [ToolSpec] = []
        for e in catalog.scan() where e.isValid {
            guard let m = e.manifest, let dir = SkillCatalog.canonical(e.path.path),
                  await isActive(e.name, URL(fileURLWithPath: dir, isDirectory: true)),
                  let name = Self.exposedName(e.name, taken: taken) else { continue }
            out.append(ToolSpec(name: name, description: m.description, parameters: m.schema, readOnly: m.readonly))
        }
        let names = Set(out.map(\.name))
        offered.withLock { $0 = names }
        return out
    }

    public func describe(_ call: ToolCall) async -> ActionDescription {
        switch await request(call) {
        case .failure(let f): return ActionDescription(kind: .invalid, summary: f.message)
        case .success(let (entry, manifest, args)):
            let list = args.map { "\($0.argument.name): \(ForeignText.line($0.text, limit: 60))" }
            let summary = list.isEmpty ? L("Tool „%@“", entry.name) : L("Tool „%@“ (%@)", entry.name, list.joined(separator: ", "))
            // Für die Rückfrage (`IslandConfirmer.question`): jedes Argument eine Zeile, Texte als JSON-Zeichenkette (ein
            // Zeilenumbruch im Wert kann so keine weitere Argumentzeile vortäuschen), Unsichtbares sichtbar gemacht.
            // Dateien (Typ `file`) zusätzlich mit Name und Größe (B3).
            let files = args.filter { $0.argument.kind == .file }.compactMap { FileMentions.file($0.text, home: environment.home, base: nil) }
            let text = (args.map { "\($0.argument.name): \(ChangeText.visible(Self.shown($0)))" } + FileMentions.lines(files, target: nil))
                .joined(separator: "\n")
            return ActionDescription(kind: .script, summary: ForeignText.line(summary, limit: 160), text: text.isEmpty ? nil : text,
                                     scriptConfirm: manifest.confirm, title: L("Tool „%@“ ausführen", entry.name))
        }
    }

    /// Ohne Argumente: Art `script` mit `confirm` aus TOOL.md (`describe` mit leeren Argumenten wäre bei Pflichtargumenten ungültig).
    public func probe(_ name: String) async -> ActionDescription {
        let folder = name.hasPrefix(Self.collisionPrefix) ? String(name.dropFirst(Self.collisionPrefix.count)) : name
        guard SkillCatalog.validName(folder), let manifest = catalog.entry(folder: folder)?.manifest else {
            return ActionDescription(kind: .invalid, summary: "Unknown tool: \(ForeignText.line(name, limit: 64))")
        }
        return ActionDescription(kind: .script, summary: L("Tool „%@“", folder), scriptConfirm: manifest.confirm)
    }

    public func run(_ call: ToolCall) async -> ToolResult {
        let (entry, manifest, args): (ToolEntry, ToolManifest, [ResolvedArgument])
        switch await request(call) {
        case .failure(let f): return .error(f.modelText)
        case .success(let r): (entry, manifest, args) = r
        }
        // Ordner einmal auflösen; geprüft (gehasht) und gestartet wird genau dort, unmittelbar hintereinander.
        let paths: (dir: String, script: String)
        switch catalog.launchPaths(entry) {
        case .failure(let f): return .error(f.modelText)
        case .success(let p): paths = p
        }
        guard await isActive(entry.name, URL(fileURLWithPath: paths.dir, isDirectory: true)) else {
            return .error("Tool \"\(entry.name)\" is no longer active (changed or turned off). Do not retry; tell the user to check it in Lotse's settings.")
        }
        let request = ScriptRequest(
            executable: paths.script, directory: paths.dir, arguments: Self.argv(args),
            environment: await environment.variables(toolDirectory: paths.dir, arguments: args), timeout: .seconds(manifest.timeout))
        let output: ScriptOutput
        switch await runner.run(request) {
        case .failure(let f):
            await trace?.script(name: entry.name, exit: nil, ms: 0, status: "notStarted", stdoutBytes: 0, stderrBytes: 0)
            return ToolResult(text: f.modelText, isError: true, isObservation: false)
        case .success(let o): output = o
        }
        await trace?.script(name: entry.name, exit: output.exitCode.map(Int.init), ms: output.milliseconds, status: Self.traceStatus(output.status),
                            stdoutBytes: output.stdoutBytes, stderrBytes: output.stderrBytes)
        return Self.result(output, name: entry.name, timeout: manifest.timeout)
    }

    /// Wert für die Rückfrage: Text und Auswahl als JSON-Zeichenkette (Anführungszeichen, `\n` statt Umbruch), sonst roh.
    static func shown(_ a: ResolvedArgument) -> String {
        switch a.argument.kind {
        case .string, .enumeration, .file: jsonString(a.text)
        case .integer, .number, .boolean: a.text
        }
    }

    static func jsonString(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where u.value < 0x20: out += String(format: "\\u%04X", u.value)
            default: out.unicodeScalars.append(u)
            }
        }
        return out + "\""
    }

    /// `--name wert` je Argument, boolean nur `--name` (wahr) oder nichts. Nie in eine Shell-Zeile eingesetzt.
    static func argv(_ args: [ResolvedArgument]) -> [String] {
        args.flatMap { a -> [String] in
            if let flag = a.flag { return flag ? ["--\(a.argument.name)"] : [] }
            return ["--\(a.argument.name)", a.text]
        }
    }

    static func traceStatus(_ s: ScriptOutput.Status) -> String {
        switch s {
        case .exited: "exited"
        case .signaled(let n): "signal \(n)"
        case .timedOut: "timeout"
        case .cancelled: "cancelled"
        }
    }

    /// Ergebnis fürs Modell; immer Fremdinhalt (Skripte holen oft Daten von außen), auch die Fehlermeldung.
    static func result(_ o: ScriptOutput, name: String, timeout: Int) -> ToolResult {
        // Ob gekürzt wurde, sagt der Runner (behaltene gegen geschriebene Bytes); die Zahl nennt, was zu sehen ist.
        func cut(_ text: String, truncated: Bool, total: Int) -> String {
            truncated ? text + "\n[Truncated: the first \(SkillCatalog.size(text.utf8.count)) of \(SkillCatalog.size(total)).]" : text
        }
        let stdout = cut(o.stdout.trimmingCharacters(in: .whitespacesAndNewlines), truncated: o.stdoutTruncated, total: o.stdoutBytes)
        let stderr = cut(o.stderr.trimmingCharacters(in: .whitespacesAndNewlines), truncated: o.stderrTruncated, total: o.stderrBytes)
        // Fremd ist nur die Ausgabe des Skripts (gerahmt im ToolExecutor); Lotses Satz dazu steht dahinter (`note`).
        func failed(_ what: String) -> ToolResult {
            ToolResult(text: stderr, isError: true, isObservation: true, foreignText: true,
                       note: what + (stderr.isEmpty ? "" : " Its error output is above."))
        }
        switch o.status {
        case .exited(0):
            return stdout.isEmpty ? ToolResult(text: "(No output.)", isObservation: true) : ToolResult(text: stdout, isObservation: true, foreignText: true)
        case .exited(let code):
            var r = failed("Tool \"\(name)\" failed (exit \(code)).")
            r.note = r.note! + (stderr.isEmpty ? " No error message." : "")
                + "\nDo not repeat the identical call; fix an argument only if the error names one, otherwise tell the user."
            return r
        case .signaled(let n):
            return failed("Tool \"\(name)\" was ended by signal \(n).")
        case .timedOut:
            return failed("Tool \"\(name)\" exceeded its time limit of \(timeout) s and was stopped.")
        case .cancelled:
            return ToolResult(text: "Cancelled.", isError: true, isObservation: true)
        }
    }

    /// Gültiges, zuletzt angebotenes Tool zu diesem Aufruf samt geprüften Argumenten. Ob es noch aktiv ist (Hash), prüft erst
    /// `run` direkt vor dem Start; so wird je Aufruf nur einmal gehasht.
    private func request(_ call: ToolCall) async -> Result<(ToolEntry, ToolManifest, [ResolvedArgument]), ScriptToolFailure> {
        let name = call.name.hasPrefix(Self.collisionPrefix) ? String(call.name.dropFirst(Self.collisionPrefix.count)) : call.name
        guard offered.withLock({ $0.contains(call.name) }), SkillCatalog.validName(name), let entry = catalog.entry(folder: name), entry.isValid, let manifest = entry.manifest,
              Self.exposedName(name, taken: reservedNames) == call.name else {
            return .failure(.init(ToolError.unknownTool(call.name, offered: offered.withLock { $0.sorted() })))
        }
        return manifest.resolve(call.arguments, as: call.name).flatMap { args in
            files(args, tool: call.name).map { (entry, manifest, $0) }
        }
    }

    /// Argumente vom Typ `file`: absolut (`~`, `$HOME`, `file://` aufgelöst), vorhanden, regulär, nicht auf der Sperrliste;
    /// das Skript bekommt den absoluten Pfad (B3).
    private func files(_ args: [ResolvedArgument], tool: String) -> Result<[ResolvedArgument], ScriptToolFailure> {
        var out: [ResolvedArgument] = []
        var problems: [ToolError.Problem] = []
        for a in args {
            guard a.argument.kind == .file else { out.append(a); continue }
            let shown = ForeignText.line(a.text, limit: 120)
            guard let path = SecretPaths.expand(a.text, home: environment.home) else {
                problems.append(.other(a.argument.name, "must be an absolute path or start with ~/ (got \"\(shown)\")"))
                continue
            }
            if secrets?.protects(path) == true { return .failure(.init(ToolError.protectedPath(a.text))) }
            var st = stat()
            guard stat(path, &st) == 0 else {
                problems.append(.other(a.argument.name, "names no existing file (got \"\(shown)\")"))
                continue
            }
            guard st.st_mode & S_IFMT == S_IFREG else {
                problems.append(.other(a.argument.name, "is not a regular file (got \"\(shown)\")"))
                continue
            }
            out.append(ResolvedArgument(argument: a.argument, text: (path as NSString).standardizingPath, flag: nil))
        }
        guard problems.isEmpty else {
            return .failure(.init(ToolError.invalidArguments(tool, problems,
                hint: "Use a path from an earlier result or ask the user; do not invent one.")))
        }
        return .success(out)
    }
}
