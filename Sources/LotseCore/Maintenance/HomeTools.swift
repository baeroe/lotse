import Foundation

/// Die Werkzeuge des Lotse-MCP-Servers (`Lotse --mcp`, V2 Aufgabe 10): Namen, Beschreibungen und strenge JSON-Schemas fürs
/// Protokoll, dazu Prüfen der Argumente und Ausführen über `HomeEditor`. Ohne MCP-SDK, damit alles in Core testbar ist;
/// `LotseMCP` reicht nur durch. Texte sind englisch (sie gehen an fremde Agenten).
public struct HomeTools: Sendable {
    public enum ParamType: Sendable, Equatable {
        case string, bool, stringArray, stringMap
    }

    public struct Param: Sendable {
        public let name: String
        public let type: ParamType
        public let required: Bool
        public let description: String
    }

    public struct Definition: Sendable {
        public let name: String
        public let description: String
        public let params: [Param]
        public let readOnly: Bool
        /// Ersetzt oder entfernt Vorhandenes (nur bei `readOnly == false` von Bedeutung).
        public let destructive: Bool

        /// `{"type": "object", "properties": …, "required": …, "additionalProperties": false}`.
        public var inputSchema: JSONValue {
            var props: [String: JSONValue] = [:]
            for p in params {
                var schema: [String: JSONValue]
                switch p.type {
                case .string: schema = ["type": .string("string")]
                case .bool: schema = ["type": .string("boolean")]
                case .stringArray: schema = ["type": .string("array"), "items": .object(["type": .string("string")])]
                case .stringMap: schema = ["type": .string("object"), "additionalProperties": .object(["type": .string("string")])]
                }
                schema["description"] = .string(p.description)
                props[p.name] = .object(schema)
            }
            var out: [String: JSONValue] = ["type": .string("object"), "properties": .object(props), "additionalProperties": .bool(false)]
            let required = params.filter(\.required).map { JSONValue.string($0.name) }
            if !required.isEmpty { out["required"] = .array(required) }
            return .object(out)
        }
    }

    public struct Result: Equatable, Sendable {
        public let text: String
        public let isError: Bool
        public init(_ text: String, isError: Bool = false) { self.text = text; self.isError = isError }
    }

    public static let serverName = "lotse"
    public static let instructions = """
        Maintains the voice assistant Lotse: its script tools, skills, MCP servers, custom instructions and installed packs, \
        stored in the Lotse home folder. Nothing you write becomes active until the user confirms it in Lotse (window "Approve Changes"); \
        tell the user to do so. Deleting takes effect immediately. Never put secrets into MCP server entries: the user \
        stores them in Lotse's keychain and the entry refers to them as ${NAME}.
        """
    public static let waitingText = "Written. Waiting for confirmation in Lotse."

    public let editor: HomeEditor
    public let packs: PackManager

    /// `legacy`: alter Ort des Umzugs (`HomeSetup.migrationSource()`), damit nichts geschrieben wird, solange er aussteht.
    public init(home: LotseHome, legacy: URL? = nil, git: PackGit = PackGit()) {
        editor = HomeEditor(home: home, legacy: legacy)
        packs = PackManager(home: home, legacy: legacy, git: git)
    }

    // MARK: Definitionen

    static func nameParam(_ what: String) -> Param {
        Param(name: "name", type: .string, required: true,
              description: "Name of the \(what): a-z, 0-9 and single \"-\", at most 64 characters; it is also the folder name.")
    }
    static func filesParam(_ extra: String) -> Param {
        Param(name: "files", type: .stringMap, required: false,
              description: "Optional further small text files: relative path → content (e.g. {\"references/guide.md\": \"…\"}). \(extra)At most \(HomeEditor.maxExtraFiles) files, \(HomeEditor.maxFileBytes / 1024) KB each, \(HomeEditor.maxTotalBytes / 1024) KB in total.")
    }

    public static let definitions: [Definition] = [
        Definition(name: "list_tools", description: "List Lotse's script tools with description and state (active, waiting for confirmation in Lotse, or invalid with the reason).",
                   params: [], readOnly: true, destructive: false),
        Definition(name: "read_tool", description: "Read all files of a script tool (TOOL.md, the script, further text files) and its state.",
                   params: [nameParam("tool")], readOnly: true, destructive: false),
        Definition(name: "write_tool", description: """
            Create or replace a script tool in Lotse (folder tools/<name>/). The folder afterwards contains exactly TOOL.md, \
            the script and the given files. TOOL.md: YAML front matter between --- lines with name (= folder name), \
            description, optional args (e.g. `args:` then `  city: {type: string, description: City name, required: true}`; \
            types string, integer, number, boolean, enum with values), confirm (ask, announce or never), timeout (1-300 \
            seconds), run (script file, default run.sh), readonly (true/false); unknown fields are rejected. The script gets \
            arguments as --name value and as LOTSE_ARG_<NAME> environment variables, prints the result to stdout and is made \
            executable. TOOL.md is validated first; if it is not valid, nothing is written and the reason is returned. The \
            tool stays inactive until the user confirms it in Lotse.
            """,
                   params: [nameParam("tool"),
                            Param(name: "tool_md", type: .string, required: true, description: "Full content of TOOL.md (front matter and notes)."),
                            Param(name: "script", type: .string, required: true, description: "Content of the script named by run in TOOL.md (default run.sh); must start with #! (for example #!/bin/sh)."),
                            filesParam("They are not executable. ")],
                   readOnly: false, destructive: true),
        Definition(name: "delete_tool", description: "Delete a script tool folder from Lotse. Takes effect immediately, no confirmation needed.",
                   params: [nameParam("tool")], readOnly: false, destructive: true),
        Definition(name: "list_skills", description: "List Lotse's skills (Agent Skills format) with description and state (active, waiting for confirmation in Lotse, or invalid with the reason).",
                   params: [], readOnly: true, destructive: false),
        Definition(name: "read_skill", description: "Read all files of a skill (SKILL.md and further text files) and its state.",
                   params: [nameParam("skill")], readOnly: true, destructive: false),
        Definition(name: "write_skill", description: """
            Create or replace a skill in Lotse (folder skills/<name>/, Agent Skills format). The folder afterwards contains \
            exactly SKILL.md and the given files. SKILL.md needs front matter between --- lines with name (= folder name) and \
            description (at most 1024 characters); it is validated first, and if it is not valid nothing is written. Lotse \
            never runs files of a skill. The skill stays inactive until the user confirms it in Lotse (and switches it on).
            """,
                   params: [nameParam("skill"),
                            Param(name: "skill_md", type: .string, required: true, description: "Full content of SKILL.md."),
                            filesParam("")],
                   readOnly: false, destructive: true),
        Definition(name: "delete_skill", description: "Delete a skill folder from Lotse. Takes effect immediately, no confirmation needed.",
                   params: [nameParam("skill")], readOnly: false, destructive: true),
        Definition(name: "list_mcp_servers", description: "List the MCP servers in Lotse's mcp.json with connection, switches and state. Values that look like secrets are shown as <hidden>.",
                   params: [], readOnly: true, destructive: false),
        Definition(name: "write_mcp_server", description: """
            Create or replace one MCP server entry in Lotse's mcp.json; all other entries stay unchanged. Give command (with \
            optional args and env) for a local program, or url (with optional headers) for an HTTP server. Secrets are never \
            accepted as plain values: the user stores them in Lotse (Settings › MCP Servers › Secrets) and you write a \
            reference like ${GITHUB_TOKEN} (also inside text, e.g. "Bearer ${API_TOKEN}"); values that look like tokens are \
            rejected. Switches you omit (tools, disabledTools, disabled, prefix) keep their current value. A new or changed \
            entry waits for confirmation in Lotse; until then the previously confirmed version stays in use.
            """,
                   params: [Param(name: "name", type: .string, required: true, description: "Server name: A-Z, a-z, 0-9, \"_\" and \"-\", at most 64 characters; prefixes its tool names."),
                            Param(name: "command", type: .string, required: false, description: "Program to start (stdio server), e.g. npx or an absolute path."),
                            Param(name: "args", type: .stringArray, required: false, description: "Arguments for command."),
                            Param(name: "env", type: .stringMap, required: false, description: "Environment variables for command; secrets only as ${NAME}."),
                            Param(name: "url", type: .string, required: false, description: "http(s) address of a Streamable HTTP server."),
                            Param(name: "headers", type: .stringMap, required: false, description: "HTTP headers for url; secrets only as ${NAME}."),
                            Param(name: "tools", type: .stringArray, required: false, description: "Allow list of the server's tool names (original names); only these are offered to the model."),
                            Param(name: "disabledTools", type: .stringArray, required: false, description: "Tool names (original names) to switch off."),
                            Param(name: "disabled", type: .bool, required: false, description: "true switches the whole server off."),
                            Param(name: "prefix", type: .bool, required: false, description: "Prefix tool names with <server>_ (default true; false for gateways whose names already carry prefixes).")],
                   readOnly: false, destructive: true),
        Definition(name: "delete_mcp_server", description: "Remove one MCP server entry from Lotse's mcp.json. Takes effect immediately, no confirmation needed.",
                   params: [Param(name: "name", type: .string, required: true, description: "Server name as listed by list_mcp_servers.")],
                   readOnly: false, destructive: true),
        Definition(name: "read_instructions", description: "Read Lotse's custom instructions (instructions.md, added to the assistant's system prompt) and their state.",
                   params: [], readOnly: true, destructive: false),
        Definition(name: "write_instructions", description: "Replace Lotse's custom instructions (instructions.md, at most \(InstructionsSource.maxCharacters) characters). The new text waits for confirmation in Lotse; until then the confirmed text stays in use.",
                   params: [Param(name: "text", type: .string, required: true, description: "The complete new instructions.")],
                   readOnly: false, destructive: true),
        Definition(name: "status", description: """
            What is active in Lotse, what waits for confirmation and what is invalid, for tools, skills, MCP servers and \
            instructions. Active means confirmed in Lotse and unchanged; the user can still switch things off in Lotse's \
            settings (and skills must be switched on there), which this server cannot see.
            """,
                   params: [], readOnly: true, destructive: false),
        Definition(name: "list_packs", description: "List the packs installed in Lotse (shared bundles of tools, skills and MCP servers from git repositories) with source, pinned commit and the state of each part.",
                   params: [], readOnly: true, destructive: false),
        Definition(name: "install_pack", description: """
            Install a pack into Lotse from a git repository: github:user/repo[/path][@ref], an https:// or file:// git address \
            ([#path][@ref]), or an absolute path to a local git repository. The repository needs a lotse-pack.json (name, \
            description, version, contents such as tools/<name>, skills/<name>, mcp/<server>.json) or contains only Agent \
            Skills (skills/<name>/SKILL.md). The pack is pinned to the fetched commit; its parts are copied into Lotse and \
            stay inactive until the user confirms them in Lotse (window "Approve Changes"). Installing the same pack again \
            updates it. Fails if a part's name is already taken by something that does not come from this pack.
            """,
                   params: [Param(name: "source", type: .string, required: true, description: "Where the pack comes from, e.g. github:someone/lotse-weather or github:someone/packs/weather@v1.0.0.")],
                   readOnly: false, destructive: true),
        Definition(name: "uninstall_pack", description: "Remove an installed pack: its parts that are unchanged since installing are deleted (takes effect immediately), changed ones are left in place.",
                   params: [Param(name: "name", type: .string, required: true, description: "Pack name as listed by list_packs.")],
                   readOnly: false, destructive: true),
    ]

    // MARK: Aufruf

    /// Ein Aufruf nach dem anderen: das SDK bearbeitet Anfragen gleichzeitig, und zwei Schreibvorgänge an mcp.json (lesen,
    /// ändern, schreiben) dürfen sich nicht überholen.
    private static let serial = NSLock()

    public func call(_ name: String, arguments: JSONValue?) -> Result {
        Self.serial.lock(); defer { Self.serial.unlock() }
        guard let def = Self.definitions.first(where: { $0.name == name }) else {
            return Result(ToolError.unknownTool(name, offered: Self.definitions.map(\.name)), isError: true)
        }
        do {
            let args = try Self.validate(arguments, def)
            return try run(def.name, args)
        } catch {
            return Result(error.message, isError: true)
        }
    }

    /// Strenge Prüfung gegen die Parameter: nur bekannte Schlüssel, richtige Typen, Pflichtfelder da.
    static func validate(_ arguments: JSONValue?, _ def: Definition) throws(HomeEditor.Failure) -> [String: JSONValue] {
        let args: [String: JSONValue]
        switch arguments {
        case nil, .null?: args = [:]
        case .object(let o)?: args = o
        case let other?: throw HomeEditor.Failure(ToolError.notAnObject(def.name, got: other))
        }
        let known = Set(def.params.map(\.name))
        var problems = args.keys.sorted().filter { !known.contains($0) }.map { ToolError.Problem.unknown($0, allowed: def.params.map(\.name)) }
        for p in def.params {
            guard let v = args[p.name], v != .null else {
                if p.required { problems.append(.missing(p.name)) }
                continue
            }
            let ok = switch p.type {
            case .string: v.stringValue != nil
            case .bool: v.boolValue != nil
            case .stringArray: v.arrayValue?.allSatisfy { $0.stringValue != nil } == true
            case .stringMap: v.objectValue?.values.allSatisfy { $0.stringValue != nil } == true
            }
            guard ok else {
                let expected = switch p.type {
                case .string: "a string"
                case .bool: "true or false"
                case .stringArray: "an array of strings"
                case .stringMap: "an object with string values"
                }
                problems.append(.type(p.name, expected, got: v))
                continue
            }
        }
        if !problems.isEmpty { throw HomeEditor.Failure(ToolError.invalidArguments(def.name, problems)) }
        return args.filter { $0.value != .null }
    }

    private func run(_ tool: String, _ a: [String: JSONValue]) throws(HomeEditor.Failure) -> Result {
        func string(_ k: String) -> String { a[k]?.stringValue ?? "" }
        func strings(_ k: String) -> [String]? { a[k]?.arrayValue?.compactMap(\.stringValue) }
        func map(_ k: String) -> [String: String] { a[k]?.objectValue?.compactMapValues(\.stringValue) ?? [:] }
        switch tool {
        case "list_tools":
            return Result(Self.json(["tools": .array(editor.listTools().map(Self.itemJSON))]))
        case "read_tool":
            return Result(Self.json(try editor.readTool(string("name"))))
        case "write_tool":
            let w = try editor.writeTool(string("name"), toolMD: string("tool_md"), script: string("script"), files: map("files"))
            return Result(Self.writtenText(w, kind: "Tool", name: string("name")))
        case "delete_tool":
            try editor.deleteTool(string("name"))
            return Result(Self.deletedText(kind: "Tool", name: string("name")))
        case "list_skills":
            return Result(Self.json(["skills": .array(editor.listSkills().map(Self.itemJSON))]))
        case "read_skill":
            return Result(Self.json(try editor.readSkill(string("name"))))
        case "write_skill":
            let w = try editor.writeSkill(string("name"), skillMD: string("skill_md"), files: map("files"))
            return Result(Self.writtenText(w, kind: "Skill", name: string("name")))
        case "delete_skill":
            try editor.deleteSkill(string("name"))
            return Result(Self.deletedText(kind: "Skill", name: string("name")))
        case "list_mcp_servers":
            let servers = try editor.listMCPServers().map { item, entry -> JSONValue in
                guard case .object(var o) = Self.itemJSON(item) else { return .null }
                o["entry"] = entry
                return .object(o)
            }
            return Result(Self.json(["mcpServers": .array(servers)]))
        case "write_mcp_server":
            let spec = HomeEditor.ServerSpec(command: a["command"]?.stringValue, args: strings("args") ?? [], env: map("env"),
                                             url: a["url"]?.stringValue, headers: map("headers"), tools: strings("tools"),
                                             disabledTools: strings("disabledTools"), disabled: a["disabled"]?.boolValue,
                                             prefix: a["prefix"]?.boolValue)
            let w = try editor.writeMCPServer(string("name"), spec)
            return Result(Self.writtenText(w, kind: "MCP server", name: string("name")))
        case "delete_mcp_server":
            try editor.deleteMCPServer(string("name"))
            return Result(Self.deletedText(kind: "MCP server", name: string("name")))
        case "read_instructions":
            let r = editor.readInstructions()
            var o: [String: JSONValue] = ["text": .string(r.text), "maxCharacters": .number(Double(InstructionsSource.maxCharacters))]
            o["state"] = .string(r.state?.rawValue ?? "none")
            if let p = r.problem { o["problem"] = .string(p) }
            if r.state == .waiting { o["note"] = .string("The previously confirmed text stays in use until the user confirms this one in Lotse.") }
            return Result(Self.json(.object(o)))
        case "write_instructions":
            let w = try editor.writeInstructions(string("text"))
            return Result(Self.writtenText(w, kind: "Instructions", name: InstructionsSource.fileName))
        case "status":
            return Result(Self.json(Self.statusJSON(editor.status())))
        case "list_packs":
            return Result(Self.json(["packs": .array(try packs.list().map(Self.packJSON))]))
        case "install_pack":
            let report = try packs.install(string("source"))
            return Result(PackCommand.text(report, manager: packs, verb: "Installed")
                + "Waiting for confirmation in Lotse: nothing from this pack runs until the user confirms it there.")
        case "uninstall_pack":
            let report = try packs.uninstall(string("name"))
            return Result("Removed \(report.name). This takes effect immediately.\n" + PackCommand.partLines(report, manager: nil))
        default:
            throw HomeEditor.Failure("Unknown tool \"\(ForeignText.line(tool, limit: 64))\".")
        }
    }

    // MARK: Texte

    static func writtenText(_ w: HomeEditor.Written, kind: String, name: String) -> String {
        var lines: [String]
        switch w.state {
        case .waiting: lines = [waitingText, "\(kind): \(name)"]
        case .active: lines = ["Written. It matches what the user already confirmed in Lotse (or only switches something off), so it is active.", "\(kind): \(name)"]
        case .invalid: lines = ["Written, but Lotse considers it invalid: \(w.problem ?? "unknown reason"). Fix it and write it again.", "\(kind): \(name)"]
        }
        lines += w.warnings.map { "Warning: \($0)" }
        return lines.joined(separator: "\n")
    }

    static func deletedText(kind: String, name: String) -> String {
        "Deleted. This takes effect immediately.\n\(kind): \(name)"
    }

    static func itemJSON(_ item: HomeEditor.Item) -> JSONValue {
        var o: [String: JSONValue] = ["name": .string(item.name), "state": .string(item.state.rawValue)]
        if let d = item.description { o["description"] = .string(d) }
        if let p = item.problem { o["problem"] = .string(p) }
        if item.previousActive { o["note"] = .string("The previously confirmed version stays in use until then.") }
        return .object(o)
    }

    static func statusJSON(_ s: HomeEditor.Status) -> JSONValue {
        func group(_ items: [HomeEditor.Item]) -> JSONValue {
            func names(_ state: HomeEditor.State) -> JSONValue {
                .array(items.filter { $0.state == state }.map { .string($0.name) })
            }
            let invalid = items.filter { $0.state == .invalid }.map { i -> JSONValue in
                .object(["name": .string(i.name), "problem": .string(i.problem ?? "")])
            }
            return .object(["active": names(.active), "waiting": names(.waiting), "invalid": .array(invalid)])
        }
        var instructions: [String: JSONValue] = ["state": .string(s.instructions.state?.rawValue ?? "none")]
        if let p = s.instructions.problem { instructions["problem"] = .string(p) }
        var o: [String: JSONValue] = ["tools": group(s.tools), "skills": group(s.skills), "mcpServers": group(s.mcpServers),
                                      "instructions": .object(instructions)]
        var notes = ["Waiting items become active only after the user confirms them in Lotse (window \"Approve Changes\"). "
            + "Waiting changes to MCP servers and instructions keep the previously confirmed version in use until then."]
        if s.nothingConfirmed { notes.append("Lotse has not confirmed anything in this home yet (start Lotse once).") }
        o["note"] = .string(notes.joined(separator: " "))
        return .object(o)
    }

    static func packJSON(_ p: PackManager.Listed) -> JSONValue {
        var o: [String: JSONValue] = ["name": .string(p.name), "version": .string(p.record.version), "description": .string(p.record.description),
                                      "source": .string(p.record.origin), "linked": .bool(p.record.linked)]
        if let c = p.record.commit { o["commit"] = .string(c) }
        o["parts"] = .array(p.parts.map { part in
            var po: [String: JSONValue] = ["kind": .string(part.kind.rawValue), "name": .string(part.name), "state": .string(part.state.rawValue)]
            if part.modified { po["changedSinceInstall"] = .bool(true) }
            return .object(po)
        })
        return .object(o)
    }

    static func json(_ value: JSONValue) -> String {
        (try? value.encoded(pretty: true)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    static func json(_ object: [String: JSONValue]) -> String { json(.object(object)) }
}
