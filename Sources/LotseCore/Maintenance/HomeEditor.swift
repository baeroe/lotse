import Foundation

/// Lesen, Schreiben und Löschen in `LotseHome` für den Lotse-MCP-Server (V2 Aufgabe 10, Toolkit-Design „Lotse-MCP-Server“):
/// Skript-Tools, Skills, MCP-Server-Einträge und eigene Anweisungen. Dieselben Prüfungen wie die App (Ordnernamen,
/// TOOL.md/SKILL.md müssen gültig parsen, Größen, keine Pfade hinaus, keine Verknüpfungen), atomar geschrieben. Aktiv wird
/// nichts hiervon: der bestätigte Stand (`ApprovedState`) erkennt Neues und Geändertes an den Dateien, der Editor schreibt
/// nie `state/` und liest weder Gedächtnis, Verlauf, Protokoll, Schlüsselbund noch settings.json. Löschen wirkt sofort.
///
/// Meldungen gehen an einen Agenten (englisch); Gründe aus den Katalogen kommen aus dem String Catalog in der Sprache von
/// `L10n.language` (der Server setzt Englisch).
public struct HomeEditor: Sendable {
    public struct Failure: Error, Equatable, Sendable, CustomStringConvertible {
        /// Englisch: für den Lotse-MCP-Server, die CLI und Modelle.
        public let message: String
        /// Derselbe Text in der Sprache der Oberfläche (`L10n.language`), für Reiter und Fenster; ohne Übersetzung `message`.
        public let localized: String
        public init(_ message: String) { self.message = message; localized = message }
        public init(english: String, localized: String) { message = english; self.localized = localized }
        public var description: String { message }

        /// Text aus dem String Catalog (Schlüssel deutsch): `message` englisch, `localized` in der Oberflächensprache.
        public static func text(_ key: String, _ args: any CVarArg...) -> Failure {
            Failure(english: L10n.format(key, language: .en, args), localized: L10n.format(key, args))
        }

        /// Wie `text`, aber mit eigenen Werten je Fassung (z. B. „tool“ englisch, „Werkzeug“ in der Oberflächensprache).
        public static func text(_ key: String, english: [any CVarArg], localized: [any CVarArg]) -> Failure {
            Failure(english: L10n.format(key, language: .en, english), localized: L10n.format(key, localized))
        }

        /// „<label>: <grund>“ in beiden Fassungen (`label` ist ein Name oder Pfad, sprachunabhängig).
        public func prefixed(_ label: String) -> Failure { prefixed(english: label, localized: label) }

        /// Wie `prefixed`, mit eigener Bezeichnung je Fassung (z. B. „skill ticket“ englisch, „Skill ticket“ lokalisiert).
        public func prefixed(english: String, localized label: String) -> Failure {
            Failure(english: "\(english): \(message)", localized: "\(label): \(localized)")
        }

        /// Ein Satz dahinter, in beiden Fassungen.
        public func appending(_ more: Failure) -> Failure {
            Failure(english: message + " " + more.message, localized: localized + " " + more.localized)
        }
    }

    /// Zustand eines Eintrags aus Sicht des Servers.
    public enum State: String, Sendable {
        /// In Lotse bestätigt und unverändert.
        case active
        /// Neu oder geändert, wartet auf „Übernehmen“ in Lotse.
        case waiting
        /// Kann so nicht laufen (Grund in `problem`).
        case invalid
    }

    public struct Item: Equatable, Sendable {
        public let name: String
        public let description: String?
        public let state: State
        public let problem: String?
        /// Bei wartenden Änderungen an Anweisungen und MCP-Servern gilt bis dahin die bestätigte Fassung.
        public let previousActive: Bool
    }

    /// Ergebnis eines Schreibvorgangs.
    public struct Written: Equatable, Sendable {
        public let state: State
        public let problem: String?
        public let warnings: [String]
    }

    /// Weitere Dateien neben TOOL.md/Skript bzw. SKILL.md: so viele, so groß.
    public static let maxExtraFiles = 32
    public static let maxFileBytes = 256 * 1024
    public static let maxTotalBytes = 1024 * 1024
    static let maxPathBytes = 255
    static let maxPathDepth = 4
    /// mcp.json: Namen (werden zu Präfixen von Werkzeugnamen) und Grenzen je Eintrag.
    public static let maxServerNameLength = 64
    static let maxListItems = 64
    static let maxValueLength = 4096

    public let home: LotseHome
    /// Alter Ort des Umzugs (`HomeSetup.migrationSource()`), nur beim Standard-Zuhause; nil sonst.
    public let legacy: URL?

    public init(home: LotseHome, legacy: URL? = nil) { self.home = home; self.legacy = legacy }

    // MARK: Zustand

    /// Bestätigter Stand frisch von der Platte (die App kann inzwischen bestätigt haben). Nur lesen: `load` ohne
    /// `approveExisting` schreibt nichts, `settle`/`approve` ruft der Server nie.
    func approvals() -> ApprovedState {
        let state = ApprovedState.standard(home)
        state.load(approveExisting: false)
        return state
    }

    func state(_ approvals: ApprovedState, _ kind: ApprovalKind, _ key: String, problem: String?) -> (State, String?, Bool) {
        if let problem { return (.invalid, problem, approvals.approvedHash(kind, key) != nil && kind.keepsApprovedWhilePending) }
        switch approvals.status(kind, key) {
        case .approved: return (.active, nil, false)
        case .new: return (.waiting, nil, false)
        case .changed: return (.waiting, nil, kind.keepsApprovedWhilePending)
        case .invalid(let p): return (.invalid, p, kind.keepsApprovedWhilePending)
        case .deleted: return (.invalid, "missing", false)
        }
    }

    // MARK: Tools

    public func listTools() -> [Item] {
        let approvals = approvals()
        return ToolCatalog(root: home.toolsDirectory).scan().map { e in
            let (s, p, prev) = state(approvals, .tool, e.name, problem: e.problem)
            return Item(name: e.name, description: e.manifest?.description, state: s, problem: p, previousActive: prev)
        }
    }

    public func readTool(_ name: String) throws(Failure) -> JSONValue {
        let dir = try existingFolder(home.toolsDirectory, name, kind: "Tool")
        let entry = ToolCatalog(root: home.toolsDirectory).entry(folder: name)
        let (s, p, _) = state(approvals(), .tool, name, problem: entry?.problem)
        return try folderJSON(dir, name: name, state: s, problem: p)
    }

    /// Ersetzt `tools/<name>/` ganz durch TOOL.md, das Skript (Name aus `run`, Standard run.sh, ausführbar) und `files`.
    @discardableResult
    public func writeTool(_ name: String, toolMD: String, script: String, files: [String: String] = [:]) throws(Failure) -> Written {
        try requireReady()
        try checkName(name)
        guard toolMD.utf8.count <= ToolCatalog.maxManifestBytes else {
            throw Failure("tool_md is too large (\(toolMD.utf8.count) bytes, at most \(ToolCatalog.maxManifestBytes)).")
        }
        let manifest: ToolManifest
        do { manifest = try ToolManifest.parse(toolMD, folder: name) } catch {
            throw Failure("TOOL.md is not valid: \(error.message). Nothing was written.")
        }
        try checkPath(manifest.run, field: "run in TOOL.md")
        guard script.hasPrefix("#!") else {
            throw Failure("script must start with a #! line (for example #!/bin/sh): Lotse runs it directly, without a shell.")
        }
        guard !script.contains("\0") else { throw Failure("script must be text without NUL characters.") }
        guard script.utf8.count <= Self.maxFileBytes else {
            throw Failure("script is too large (\(script.utf8.count) bytes, at most \(Self.maxFileBytes)).")
        }
        var all = [SnapshotFile(path: ToolCatalog.manifestFile, data: Data(toolMD.utf8)),
                   SnapshotFile(path: manifest.run, data: Data(script.utf8), executable: true)]
        all += try extraFiles(files, reserved: [ToolCatalog.manifestFile, manifest.run])
        try checkLayout(all)
        try writeFolder(.tools, name, Snapshot(files: all))
        let entry = ToolCatalog(root: home.toolsDirectory).entry(folder: name)
        let (s, p, _) = state(approvals(), .tool, name, problem: entry?.problem)
        return Written(state: s, problem: p, warnings: [])
    }

    public func deleteTool(_ name: String) throws(Failure) { try deleteFolder(.tools, .tool, name, kind: "Tool") }

    // MARK: Skills

    public func listSkills() -> [Item] {
        let approvals = approvals()
        return SkillCatalog(root: home.skillsDirectory).scan().map { e in
            let (s, p, prev) = state(approvals, .skill, e.name, problem: e.problem)
            return Item(name: e.name, description: e.description.isEmpty ? nil : e.description, state: s, problem: p, previousActive: prev)
        }
    }

    public func readSkill(_ name: String) throws(Failure) -> JSONValue {
        let dir = try existingFolder(home.skillsDirectory, name, kind: "Skill")
        let entry = SkillCatalog(root: home.skillsDirectory).entry(folder: name)
        let (s, p, _) = state(approvals(), .skill, name, problem: entry?.problem)
        return try folderJSON(dir, name: name, state: s, problem: p)
    }

    /// Ersetzt `skills/<name>/` ganz durch SKILL.md und `files` (nichts davon ausführbar: Lotse führt aus Skills nichts aus).
    @discardableResult
    public func writeSkill(_ name: String, skillMD: String, files: [String: String] = [:]) throws(Failure) -> Written {
        try requireReady()
        try checkName(name)
        guard skillMD.utf8.count <= SkillCatalog.maxSkillFileBytes else {
            throw Failure("skill_md is too large (\(skillMD.utf8.count) bytes, at most \(SkillCatalog.maxSkillFileBytes)).")
        }
        guard !skillMD.contains("\0") else { throw Failure("skill_md must be text without NUL characters.") }
        do throws(SkillFrontmatter.Problem) {
            let head = try SkillFrontmatter.parse(skillMD).fields
            if let problem = SkillCatalog.headProblem(head, folder: name) { throw SkillFrontmatter.Problem(problem) }
        } catch {
            throw Failure("SKILL.md is not valid: \(error.message). Nothing was written.")
        }
        var all = [SnapshotFile(path: "SKILL.md", data: Data(skillMD.utf8))]
        all += try extraFiles(files, reserved: ["SKILL.md"])
        try checkLayout(all)
        try writeFolder(.skills, name, Snapshot(files: all))
        let entry = SkillCatalog(root: home.skillsDirectory).entry(folder: name)
        let (s, p, _) = state(approvals(), .skill, name, problem: entry?.problem)
        return Written(state: s, problem: p, warnings: [])
    }

    public func deleteSkill(_ name: String) throws(Failure) { try deleteFolder(.skills, .skill, name, kind: "Skill") }

    // MARK: MCP-Server

    /// Ein MCP-Server-Eintrag, wie ein Agent ihn schreibt. `nil` bei Schaltern heißt: so lassen, wie er in der Datei steht.
    public struct ServerSpec: Equatable, Sendable {
        public var command: String?
        public var args: [String]
        public var env: [String: String]
        public var url: String?
        public var headers: [String: String]
        public var tools: [String]?
        public var disabledTools: [String]?
        public var disabled: Bool?
        public var prefix: Bool?

        public init(command: String? = nil, args: [String] = [], env: [String: String] = [:], url: String? = nil,
                    headers: [String: String] = [:], tools: [String]? = nil, disabledTools: [String]? = nil,
                    disabled: Bool? = nil, prefix: Bool? = nil) {
            self.command = command; self.args = args; self.env = env; self.url = url; self.headers = headers
            self.tools = tools; self.disabledTools = disabledTools; self.disabled = disabled; self.prefix = prefix
        }
    }

    /// Die Einträge aus mcp.json, Werte, die wie Geheimnisse aussehen, ersetzt durch `<hidden>` (Verweise bleiben sichtbar).
    public func listMCPServers() throws(Failure) -> [(item: Item, entry: JSONValue)] {
        guard let config = try readMCPConfig() else { return [] }
        let approvals = approvals()
        return config.rawServers.sorted { $0.key < $1.key }.map { name, value in
            let (s, p, prev) = state(approvals, .mcpServer, name, problem: config.errors[name])
            return (Item(name: name, description: nil, state: s, problem: p, previousActive: prev), Self.redacted(value))
        }
    }

    /// Setzt genau den Eintrag `name` in mcp.json; alle anderen Einträge und Schlüssel bleiben, wie sie sind.
    @discardableResult
    public func writeMCPServer(_ name: String, _ spec: ServerSpec) throws(Failure) -> Written {
        try requireReady()
        try checkServerName(name)
        let warnings = try checkServer(spec).map(\.message)
        try MCPConfigLock.withLock(home.mcpFile) { () throws(Failure) in try writeEntry(name, spec) }
        let (s, p, _) = state(approvals(), .mcpServer, name, problem: nil)
        return Written(state: s, problem: p, warnings: warnings)
    }

    /// Lesen, den Eintrag setzen, schreiben; unter `MCPConfigLock`.
    private func writeEntry(_ name: String, _ spec: ServerSpec) throws(Failure) {
        var config = try readMCPConfig() ?? .empty
        // Auf macOS ist die Platte meist ohne Groß-/Kleinschreibung: zwei solche Namen teilten sich die bestätigte Kopie.
        if let other = config.rawServers.keys.first(where: { $0 != name && $0.lowercased() == name.lowercased() }) {
            throw Failure("There is already an MCP server \"\(ForeignText.line(other, limit: 64))\"; names must differ in more than upper/lower case. Nothing was written.")
        }
        var entry = config.rawServers[name]?.objectValue ?? [:]
        for k in ["command", "args", "env", "url", "headers"] { entry[k] = nil }
        if let command = spec.command {
            entry["command"] = .string(command)
            if !spec.args.isEmpty { entry["args"] = .array(spec.args.map(JSONValue.string)) }
            if !spec.env.isEmpty { entry["env"] = .object(spec.env.mapValues(JSONValue.string)) }
        } else if let url = spec.url {
            entry["url"] = .string(url)
            if !spec.headers.isEmpty { entry["headers"] = .object(spec.headers.mapValues(JSONValue.string)) }
        }
        // Schalter nur, wenn angegeben; sonst bleibt, was der Nutzer eingestellt hat (auch `autoApprove`, das der Server nie setzt).
        if let tools = spec.tools { entry["tools"] = .array(tools.map(JSONValue.string)) }
        if let off = spec.disabledTools { entry["disabledTools"] = off.isEmpty ? nil : .array(off.map(JSONValue.string)) }
        if let disabled = spec.disabled { entry["disabled"] = disabled ? .bool(true) : nil }
        if let prefix = spec.prefix { entry["prefix"] = prefix ? nil : .bool(false) }
        config.setRaw(name, .object(entry))
        if let problem = config.errors[name] { throw Failure("The entry is not valid: \(problem) Nothing was written.") }
        try saveMCPConfig(config)
    }

    public func deleteMCPServer(_ name: String) throws(Failure) {
        try requireReady()
        try MCPConfigLock.withLock(home.mcpFile) { () throws(Failure) in
            guard var config = try readMCPConfig(), config.rawServers[name] != nil else {
                throw Failure("There is no MCP server \"\(ForeignText.line(name, limit: 64))\" in mcp.json.")
            }
            config.setRaw(name, nil)
            try saveMCPConfig(config)
        }
    }

    /// mcp.json lesen; nil, wenn es sie nicht gibt. Verknüpfung oder kaputtes JSON: Fehler (nichts wird angefasst).
    func readMCPConfig() throws(Failure) -> MCPConfigFile? {
        let file = home.mcpFile
        var st = stat()
        guard lstat(file.path, &st) == 0 else {
            if errno == ENOENT { return nil }
            throw Failure.text("mcp.json ist nicht lesbar.")
        }
        guard st.st_mode & S_IFMT == S_IFREG else {
            throw Failure.text("mcp.json ist eine Verknüpfung oder keine normale Datei; Lotse bearbeitet nur eine echte Datei im Lotse-Ordner. Nichts wurde geändert.")
        }
        do {
            let (data, _) = try Snapshot.read(file.path, limit: 1024 * 1024)
            return try MCPConfigFile.parse(data)
        } catch {
            throw Failure.text("mcp.json ist kein gültiges JSON (oder zu groß); korrigiere die Datei zuerst von Hand oder in Lotse. Nichts wurde geändert.")
        }
    }

    func saveMCPConfig(_ config: MCPConfigFile) throws(Failure) {
        // Vor dem Schreiben noch einmal: mcp.json als Verknüpfung fassen wir nicht an.
        var st = stat()
        if lstat(home.mcpFile.path, &st) == 0, st.st_mode & S_IFMT != S_IFREG {
            throw Failure.text("mcp.json ist eine Verknüpfung oder keine normale Datei. Nichts wurde geändert.")
        }
        // Nicht `config.save(to:)`: das löst Verknüpfungen auf. `replaceFile` benennt eine neue Datei über den Eintrag selbst
        // (taucht dort inzwischen eine Verknüpfung auf, ersetzt es sie, statt ihr Ziel zu beschreiben).
        let mode = st.st_mode & S_IFMT == S_IFREG ? st.st_mode & 0o777 : 0o600
        do { try Snapshot.replaceFile(home.mcpFile, with: config.encoded(), mode: mode) } catch {
            throw Failure.text("mcp.json konnte nicht geschrieben werden: %@", error.localizedDescription)
        }
    }

    func checkServerName(_ name: String) throws(Failure) {
        let ok = (1...Self.maxServerNameLength).contains(name.count) && name.first.map { $0.isASCII && ($0.isLetter || $0.isNumber) } == true
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
        guard ok else {
            throw Failure.text("Ungültiger Servername: erlaubt sind A-Z, a-z, 0-9, „_“ und „-“, am Anfang ein Buchstabe oder eine Ziffer, höchstens %lld Zeichen (er steht vor den Werkzeugnamen).", Self.maxServerNameLength)
        }
    }

    /// Prüft Verbindung und Schalter; Warnungen zurück, Ablehnungen als Fehler.
    func checkServer(_ spec: ServerSpec) throws(Failure) -> [Failure] {
        var findings: [SecretCheck.Finding] = []
        func text(_ value: String, _ place: String) throws(Failure) {
            guard !value.contains("\0"), value.count <= Self.maxValueLength else {
                throw Failure.text("%@ muss Text ohne NUL-Zeichen sein, höchstens %lld Zeichen.", place, Self.maxValueLength)
            }
        }
        func list(_ values: [String], _ place: String) throws(Failure) {
            guard values.count <= Self.maxListItems else { throw Failure.text("%@ hat zu viele Einträge (höchstens %lld).", place, Self.maxListItems) }
            for (i, v) in values.enumerated() { try text(v, "\(place)[\(i)]") }
        }
        switch (spec.command, spec.url) {
        case (.some, .some): throw Failure.text("Gib entweder command (ein lokales Programm) oder url (einen HTTP-Server) an, nicht beides.")
        case (nil, nil): throw Failure.text("Gib command (ein lokales Programm) oder url (einen HTTP-Server) an.")
        case (let command?, nil):
            guard !command.trimmingCharacters(in: .whitespaces).isEmpty else { throw Failure.text("command ist leer.") }
            guard spec.headers.isEmpty else { throw Failure.text("headers gelten nur für url-Server; für command-Server env verwenden.") }
            try text(command, "command")
            if let f = SecretCheck.check(command, place: "command", sensitive: false) { findings.append(f) }
            try list(spec.args, "args")
            for (i, arg) in spec.args.enumerated() {
                if let f = SecretCheck.check(arg, place: "args[\(i)]", sensitive: false) { findings.append(f) }
            }
            // `--token xyz`: das Argument nach einem Geheimnis-Schalter trägt sicher eines.
            for (i, arg) in spec.args.enumerated().dropFirst() where Self.isSecretFlag(spec.args[i - 1]) {
                if let f = SecretCheck.check(arg, place: "args[\(i)]", sensitive: true) { findings.append(f) }
            }
            for (i, arg) in spec.args.enumerated() {
                guard arg.hasPrefix("-"), let eq = arg.firstIndex(of: "="), Self.isSecretFlag(String(arg[..<eq])) else { continue }
                if let f = SecretCheck.check(String(arg[arg.index(after: eq)...]), place: "args[\(i)]", sensitive: true) { findings.append(f) }
            }
            guard spec.env.count <= Self.maxListItems else { throw Failure.text("env hat zu viele Variablen (höchstens %lld).", Self.maxListItems) }
            for (key, value) in spec.env.sorted(by: { $0.key < $1.key }) {
                guard key.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil, key.count <= 128 else {
                    throw Failure.text("env: „%@“ ist kein gültiger Variablenname.", ForeignText.line(key, limit: 64))
                }
                try text(value, "env.\(key)")
                if let f = SecretCheck.check(value, place: "env.\(key)", sensitive: SecretCheck.isSensitiveName(key)) { findings.append(f) }
            }
        case (nil, let url?):
            guard spec.args.isEmpty, spec.env.isEmpty else { throw Failure.text("args und env gelten nur für command-Server.") }
            try text(url, "url")
            // `${NAME}` ist kein gültiges URL-Zeichen: zum Prüfen von Schema und Host durch einen Platzhalter ersetzt.
            let plain = url.replacing(SecretCheck.referencePattern, with: "x")
            guard let u = URL(string: plain), ["http", "https"].contains(u.scheme?.lowercased() ?? ""), u.host?.isEmpty == false else {
                throw Failure.text("url muss eine http- oder https-Adresse mit Host sein.")
            }
            findings += SecretCheck.checkURL(url, place: "url")
            guard spec.headers.count <= Self.maxListItems else { throw Failure.text("headers hat zu viele Einträge (höchstens %lld).", Self.maxListItems) }
            for (key, value) in spec.headers.sorted(by: { $0.key < $1.key }) {
                guard key.wholeMatch(of: /[A-Za-z0-9!#$%&'*+.^_`|~-]+/) != nil, key.count <= 128 else {
                    throw Failure.text("headers: „%@“ ist kein gültiger Header-Name.", ForeignText.line(key, limit: 64))
                }
                try text(value, "headers.\(key)")
                let sensitive = SecretCheck.isSensitiveName(key) || ["authorization", "proxy-authorization"].contains(key.lowercased())
                if let f = SecretCheck.check(value, place: "headers.\(key)", sensitive: sensitive) { findings.append(f) }
            }
        }
        for (field, values) in [("tools", spec.tools), ("disabledTools", spec.disabledTools)] {
            if let values { try list(values, field) }
        }
        var warnings: [Failure] = []
        for f in findings {
            switch f {
            case .reject(let reason): throw reason.appending(.text("Nichts wurde geschrieben."))
            case .warn(let text): warnings.append(text)
            }
        }
        return warnings
    }

    /// `--token`, `--api-key`, `-p`? Nur Schalter, deren Name ein Geheimnis erwarten lässt.
    static func isSecretFlag(_ arg: String) -> Bool {
        guard arg.hasPrefix("-") else { return false }
        return SecretCheck.isSensitiveName(String(arg.drop { $0 == "-" }))
    }

    /// Für `list_mcp_servers`: Werte, die wie Geheimnisse aussehen, und Werte an Geheimnis-Orten ohne Verweis werden `<hidden>`.
    static func redacted(_ entry: JSONValue) -> JSONValue {
        guard case .object(var o) = entry else { return entry }
        let hidden = JSONValue.string("<hidden>")
        func hide(_ v: String, sensitive: Bool) -> Bool {
            switch SecretCheck.check(v, place: "", sensitive: sensitive) {
            case nil: false
            case .reject?, .warn?: true
            }
        }
        if let args = o["args"]?.arrayValue {
            o["args"] = .array(args.enumerated().map { i, a in
                guard let s = a.stringValue else { return a }
                let afterFlag = i > 0 && (args[i - 1].stringValue.map(isSecretFlag) ?? false)
                return hide(s, sensitive: afterFlag) ? hidden : a
            })
        }
        for field in ["env", "headers"] {
            guard let map = o[field]?.objectValue else { continue }
            o[field] = .object(Dictionary(uniqueKeysWithValues: map.map { k, v in
                guard let s = v.stringValue else { return (k, v) }
                let sensitive = SecretCheck.isSensitiveName(k) || k.lowercased().hasSuffix("authorization")
                return (k, hide(s, sensitive: sensitive) ? hidden : v)
            }))
        }
        if let url = o["url"]?.stringValue, !SecretCheck.checkURL(url, place: "").isEmpty {
            o["url"] = .string(SecretCheck.URLParts(url).stripped + " <query and credentials hidden>")
        }
        return .object(o)
    }

    // MARK: Anweisungen

    public func readInstructions() -> (text: String, state: State?, problem: String?) {
        let approvals = approvals()
        guard let snapshot = approvals.source(.instructions)?.snapshot(InstructionsSource.key) else { return ("", nil, nil) }
        switch snapshot {
        case .failure(let p): return ("", .invalid, p.message)
        case .success(let s):
            let text = s.file(InstructionsSource.fileName).flatMap { String(data: $0.data, encoding: .utf8) } ?? ""
            let (current, problem, _) = self.state(approvals, .instructions, InstructionsSource.key, problem: nil)
            return (text, current, problem)
        }
    }

    @discardableResult
    public func writeInstructions(_ text: String) throws(Failure) -> Written {
        try requireReady()
        guard text.count <= InstructionsSource.maxCharacters else {
            throw Failure("text is too long (\(text.count) characters, at most \(InstructionsSource.maxCharacters)). Nothing was written.")
        }
        guard !text.contains("\0") else { throw Failure("text must not contain NUL characters.") }
        var st = stat()
        if lstat(home.instructionsFile.path, &st) == 0, st.st_mode & S_IFMT != S_IFREG {
            throw Failure("instructions.md is a symbolic link or not a regular file; Lotse's MCP server only edits a real file inside the Lotse home. Nothing was changed.")
        }
        do { try Snapshot.replaceFile(home.instructionsFile, with: Data(text.utf8)) } catch {
            throw Failure("instructions.md could not be written: \(error.localizedDescription)")
        }
        let (s, p, _) = state(approvals(), .instructions, InstructionsSource.key, problem: nil)
        return Written(state: s, problem: p, warnings: [])
    }

    // MARK: Status

    public struct Status: Sendable {
        public let tools: [Item]
        public let skills: [Item]
        public let mcpServers: [Item]
        public let instructions: (state: State?, problem: String?)
        /// approved.json fehlt oder ist kaputt: nichts gilt als bestätigt.
        public let nothingConfirmed: Bool
    }

    public func status() -> Status {
        let servers = (try? listMCPServers().map(\.item)) ?? []
        let instructions = readInstructions()
        var st = stat()
        let confirmed = lstat(home.approvedFile.path, &st) == 0
        return Status(tools: listTools(), skills: listSkills(), mcpServers: servers,
                      instructions: (instructions.state, instructions.problem), nothingConfirmed: !confirmed)
    }

    // MARK: Ordner

    /// Geschrieben wird nur in ein Zuhause, in dem Lotse schon einmal gestartet ist: es gibt `state/approved.json`, kein Umzug
    /// aus `~/.config/lotse` steht aus und keiner ist halb fertig (`.migrating`). Sonst könnte der erste Start der App, der alles
    /// Vorhandene als bestätigt übernimmt, auch das hier Geschriebene übernehmen. Nur Dateiprüfungen, kein Schlüsselbund.
    func requireReady() throws(Failure) {
        guard SkillCatalog.isDirectory(home.root.path) else {
            throw Failure.text("Den Lotse-Ordner %@ gibt es noch nicht. Starte Lotse zuerst einmal. Nichts wurde geschrieben.", home.root.path)
        }
        var st = stat()
        let pending = lstat(home.root.appendingPathComponent(HomeMigration.markerName).path, &st) == 0
            || legacy.map { HomeMigration.isPending(home: home, legacy: $0) } == true
        let neverStarted = lstat(home.approvedFile.path, &st) != 0
        guard !pending, !neverStarted else {
            throw Failure.text("Lotse hat %@ noch nicht eingerichtet (erster Start oder Umzug aus ~/.config/lotse steht aus). Starte Lotse zuerst einmal. Nichts wurde geschrieben.", home.root.path)
        }
    }

    func checkName(_ name: String) throws(Failure) {
        guard SkillCatalog.validName(name) else {
            throw Failure("Invalid name \"\(ForeignText.line(name, limit: 64))\": use a-z, 0-9 and single \"-\" (not at the start or end), at most \(SkillCatalog.maxNameLength) characters. It is also the folder name.")
        }
    }

    /// Relativer Pfad im Ordner: keine leeren, „.“-, „..“- oder versteckten Teile, nicht absolut, kein `~`, kein `\`, höchstens
    /// `maxPathDepth` Ebenen.
    func checkPath(_ path: String, field: String) throws(Failure) {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        let ok = !path.isEmpty && path.utf8.count <= Self.maxPathBytes && !path.hasPrefix("/") && !path.hasPrefix("~")
            && !path.contains("\0") && !path.contains("\\") && parts.count <= Self.maxPathDepth
            && parts.allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") }
            && path.unicodeScalars.allSatisfy { ![.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) }
        guard ok else {
            throw Failure("\(field): \"\(ForeignText.line(path, limit: 80))\" is not allowed. Use a relative path inside the folder such as references/guide.md (no \"..\", no hidden names, no control or direction characters, not absolute, at most \(Self.maxPathDepth) levels).")
        }
    }

    func extraFiles(_ files: [String: String], reserved: [String]) throws(Failure) -> [SnapshotFile] {
        guard files.count <= Self.maxExtraFiles else { throw Failure("files has too many entries (at most \(Self.maxExtraFiles)).") }
        var out: [SnapshotFile] = []
        for (path, content) in files.sorted(by: { $0.key < $1.key }) {
            try checkPath(path, field: "files")
            guard !reserved.contains(where: { $0.lowercased() == path.lowercased() }) else {
                throw Failure("files: \"\(ForeignText.line(path, limit: 80))\" is given separately; do not repeat it in files.")
            }
            guard !content.contains("\0") else { throw Failure("files: \"\(ForeignText.line(path, limit: 80))\" must be text without NUL characters.") }
            guard content.utf8.count <= Self.maxFileBytes else {
                throw Failure("files: \"\(ForeignText.line(path, limit: 80))\" is too large (at most \(Self.maxFileBytes) bytes).")
            }
            out.append(SnapshotFile(path: path, data: Data(content.utf8)))
        }
        return out
    }

    /// Keine zwei Pfade, die auf einer Platte ohne Groß-/Kleinschreibung gleich sind, keine Datei, die zugleich Ordner eines
    /// anderen Pfads ist, und alles zusammen höchstens `maxTotalBytes`.
    func checkLayout(_ files: [SnapshotFile]) throws(Failure) {
        let lower = files.map { $0.path.lowercased() }
        guard Set(lower).count == lower.count else { throw Failure("Two files have the same name (names are not case-sensitive on macOS).") }
        for p in lower where lower.contains(where: { $0.hasPrefix(p + "/") }) {
            throw Failure("\"\(ForeignText.line(p, limit: 80))\" is used both as a file and as a folder.")
        }
        let total = files.reduce(0) { $0 + $1.data.count }
        guard total <= Self.maxTotalBytes else { throw Failure("All files together are too large (\(total) bytes, at most \(Self.maxTotalBytes)).") }
    }

    /// Ersetzt `<area>/<name>/` ganz (über `HomeTarget`: nur ein echter Ordner im Zuhause, keiner Verknüpfung auf dem Weg
    /// folgend, auch wenn sie erst während des Schreibens auftaucht).
    func writeFolder(_ area: HomeTarget.Area, _ name: String, _ snapshot: Snapshot) throws(Failure) {
        do throws(Failure) {
            try HomeTarget.resolve(area, name, home: home, create: true).replace(with: snapshot.files)
        } catch {
            throw error.appending(.text("Nichts wurde geschrieben."))
        }
    }

    /// Ordner zum Lesen. Eine Verknüpfung wird nicht gelesen: sie kann überallhin zeigen, auch auf LotseHome selbst
    /// (Gedächtnis, settings.json), und der Server liest nur Tools und Skills.
    func existingFolder(_ root: URL, _ name: String, kind: String) throws(Failure) -> String {
        try checkName(name)
        var st = stat()
        if lstat(root.path, &st) == 0, st.st_mode & S_IFMT == S_IFLNK {
            throw Failure("\(root.lastPathComponent)/ is a symbolic link; Lotse's MCP server does not read through it. Open it in Lotse instead.")
        }
        if lstat(root.appendingPathComponent(name).path, &st) == 0, st.st_mode & S_IFMT == S_IFLNK {
            throw Failure("\(kind) \"\(name)\" is a symbolic link to a folder elsewhere; Lotse's MCP server does not read it. Open it in Lotse instead.")
        }
        guard let dir = SkillCatalog.canonical(root.appendingPathComponent(name).path), SkillCatalog.isDirectory(dir) else {
            throw Failure("\(kind) \"\(name)\" does not exist.")
        }
        return dir
    }

    /// Ordner löschen; ist er eine Verknüpfung, fällt nur sie weg (der Ordner, auf den sie zeigt, bleibt). Gilt sofort.
    /// Über `HomeTarget`: nur direkt im echten Bereich, keiner Verknüpfung auf dem Weg folgend.
    func deleteFolder(_ area: HomeTarget.Area, _ kind: ApprovalKind, _ name: String, kind label: String) throws(Failure) {
        try requireReady()
        let root = home.root.appendingPathComponent(area.rawValue, isDirectory: true)
        guard FolderSource(kind: kind, root: root).keys()?.contains(name) == true else {
            throw Failure("\(label) \"\(ForeignText.line(name, limit: 64))\" does not exist.")
        }
        try HomeTarget.resolve(area, name, home: home).remove()
    }

    /// Ordnerinhalt fürs Lesen: Textdateien mit Inhalt (höchstens `maxFileBytes` je Datei), andere nur mit Größe.
    func folderJSON(_ dir: String, name: String, state: State, problem: String?) throws(Failure) -> JSONValue {
        let snapshot: Snapshot
        do { snapshot = try Snapshot.folder(URL(fileURLWithPath: dir, isDirectory: true)) } catch {
            throw Failure("\(name) cannot be read: \(error.message)")
        }
        let files: [JSONValue] = snapshot.files.map { f in
            var o: [String: JSONValue] = ["path": .string(f.path), "bytes": .number(Double(f.data.count))]
            if f.executable { o["executable"] = .bool(true) }
            if f.data.count <= Self.maxFileBytes, let text = SkillCatalog.utf8(f.data) {
                o["content"] = .string(text)
            } else {
                o["content"] = .null
                o["note"] = .string(f.data.count > Self.maxFileBytes ? "too large to show" : "not a text file")
            }
            return .object(o)
        }
        var out: [String: JSONValue] = ["name": .string(name), "state": .string(state.rawValue), "files": .array(files)]
        if let problem { out["problem"] = .string(problem) }
        return .object(out)
    }
}
