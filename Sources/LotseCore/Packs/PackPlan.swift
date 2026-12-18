import Foundation

/// Ein gelesenes und geprüftes Paket (Ordner im Checkout oder, bei `link`, der Entwicklungsordner): Name, Version und je Teil
/// der Inhalt, wie er installiert würde. Geprüft wird alles, bevor irgendetwas in `LotseHome` landet:
/// - Pfade nur über echte Ordner (keine Verknüpfung auf dem Weg zum Teil, also nichts außerhalb des Pakets);
/// - Verknüpfungen im Teil nur auf Dateien darin (sonst ungültig, `Snapshot.folder`); Größe je Teil begrenzt;
/// - TOOL.md/SKILL.md wie in Lotses Katalogen, MCP-Einträge mit dem Schema von `mcp.json` und `SecretCheck`
///   (Geheimnisse nur als `${NAME}`), ohne `autoApprove` (das lockerte Rückfragen).
struct PackPlan {
    struct Part {
        let item: PackManifest.Item
        /// Inhalt eines Tools oder Skills.
        let snapshot: Snapshot?
        /// Ordner des Teils (aufgelöst), für `link`.
        let folder: URL?
        /// MCP-Eintrag wie in `mcp.json` unter `mcpServers`.
        let entry: JSONValue?
    }

    static let maxPartFiles = 200
    static let maxPartBytes = 4 * 1024 * 1024
    static let maxTotalBytes = 16 * 1024 * 1024
    static let mcpFields: Set<String> = ["command", "args", "env", "url", "headers", "tools", "disabledTools", "disabled", "prefix"]

    let name: String
    let description: String
    let version: String
    /// false: Skills-Repo ohne Manifest.
    let hasManifest: Bool
    let parts: [Part]
    let warnings: [HomeEditor.Failure]

    /// Liest das Paket in `root`. `derivedName`: Name für ein Skills-Repo ohne Manifest.
    static func read(root: URL, derivedName: String?, home: LotseHome) throws(HomeEditor.Failure) -> PackPlan {
        let rootPath = root.path
        var st = stat()
        let manifestPath = root.appendingPathComponent(PackManifest.fileName).path
        let name: String, description: String, version: String, items: [PackManifest.Item], hasManifest: Bool
        if lstat(manifestPath, &st) == 0 {
            guard st.st_mode & S_IFMT == S_IFREG else { throw .text("%@ muss eine normale Datei sein, keine Verknüpfung.", PackManifest.fileName) }
            let data: Data
            do { data = try Snapshot.read(manifestPath, limit: PackManifest.maxBytes).0 } catch {
                throw .text("%@ ist nicht lesbar: %@", PackManifest.fileName, error.message)
            }
            let m = try PackManifest.parse(data)
            (name, description, version, items, hasManifest) = (m.name, m.description, m.version, m.contents, true)
        } else {
            guard let derivedName else {
                throw .text("Keine %@ und kein brauchbarer Name für ein Skills-Repo.", PackManifest.fileName)
            }
            items = try skillsOnly(root)
            (name, description, version, hasManifest) = (derivedName, "Agent Skills", "-", false)
        }
        var parts: [Part] = [], warnings: [HomeEditor.Failure] = [], total = 0
        for item in items {
            let part = try readPart(item, root: rootPath, home: home, warnings: &warnings)
            total += part.snapshot?.byteCount ?? 0
            guard total <= maxTotalBytes else { throw .text("Das Paket ist zu groß (mehr als %lld MB).", maxTotalBytes / 1024 / 1024) }
            parts.append(part)
        }
        return PackPlan(name: name, description: description, version: version, hasManifest: hasManifest, parts: parts, warnings: warnings)
    }

    /// Repo nur mit Agent Skills: `SKILL.md` im Wurzelordner (eine Skill, Name aus ihrem Kopf) oder `skills/<name>/SKILL.md`.
    static func skillsOnly(_ root: URL) throws(HomeEditor.Failure) -> [PackManifest.Item] {
        var st = stat()
        if lstat(root.appendingPathComponent("SKILL.md").path, &st) == 0, st.st_mode & S_IFMT == S_IFREG {
            let text: String
            do { text = String(decoding: try Snapshot.read(root.appendingPathComponent("SKILL.md").path, limit: SkillCatalog.maxSkillFileBytes).0, as: UTF8.self) } catch {
                throw .text("SKILL.md ist nicht lesbar: %@", error.message)
            }
            let head: [String: String]
            do { head = try SkillFrontmatter.parse(text).fields } catch { throw .text("SKILL.md ist ungültig: %@", error.message) }
            guard let skill = head["name"], SkillCatalog.validName(skill) else {
                throw .text("SKILL.md braucht einen Namen (a-z, 0-9 und einzelne „-“).")
            }
            return [PackManifest.Item(kind: .skill, name: skill, path: ".")]
        }
        let skills = root.appendingPathComponent("skills", isDirectory: true)
        guard lstat(skills.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else {
            throw .text("Kein Lotse-Paket: Es gibt keine %@ und keine Skills (skills/<name>/SKILL.md oder SKILL.md). Tools und MCP-Server brauchen eine %@.", PackManifest.fileName, PackManifest.fileName)
        }
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: skills.path)) ?? []).sorted()
        let found = names.filter { n in
            var s = stat()
            return !n.hasPrefix(".") && lstat(skills.appendingPathComponent(n).path, &s) == 0 && s.st_mode & S_IFMT == S_IFDIR
                && lstat(skills.appendingPathComponent(n).appendingPathComponent("SKILL.md").path, &s) == 0
        }
        guard !found.isEmpty else { throw .text("Kein Lotse-Paket: In skills/ liegt keine <name>/SKILL.md.") }
        guard found.count <= PackManifest.maxContents else { throw .text("Zu viele Skills (höchstens %lld).", PackManifest.maxContents) }
        return found.map { PackManifest.Item(kind: .skill, name: $0, path: "skills/\($0)") }
    }

    /// Jeder Teil des Pfads unter `root` ist ein echter Ordner (keine Verknüpfung), der letzte hat die Art `last`.
    static func realPath(_ relative: String, in root: String, last: mode_t) throws(HomeEditor.Failure) -> String {
        if relative == "." { return root }
        var path = root
        let parts = relative.split(separator: "/")
        for (i, p) in parts.enumerated() {
            path += "/" + p
            var st = stat()
            guard lstat(path, &st) == 0 else { throw .text("%@ ist angegeben, fehlt aber im Paket.", relative) }
            let type = st.st_mode & S_IFMT
            if type == S_IFLNK {
                throw .text("%@ führt über eine Verknüpfung; ein Paket muss die Dateien selbst enthalten.", relative)
            }
            guard type == (i == parts.count - 1 ? last : S_IFDIR) else {
                throw last == S_IFDIR ? .text("%@ ist kein Ordner.", relative) : .text("%@ ist keine Datei.", relative)
            }
        }
        return path
    }

    static func readPart(_ item: PackManifest.Item, root: String, home: LotseHome,
                         warnings: inout [HomeEditor.Failure]) throws(HomeEditor.Failure) -> Part {
        let label = item.path == "." ? "SKILL.md" : item.path
        switch item.kind {
        case .tool, .skill:
            let dir = try realPath(item.path, in: root, last: S_IFDIR)
            let snapshot: Snapshot
            do {
                snapshot = try Snapshot.folder(URL(fileURLWithPath: dir, isDirectory: true), skipping: item.path == "." ? [".git"] : [],
                                               maxFiles: maxPartFiles, maxBytes: maxPartBytes)
            } catch {
                throw HomeEditor.Failure(error.message).prefixed(label)
            }
            if item.kind == .tool {
                let parent = URL(fileURLWithPath: dir).deletingLastPathComponent()
                if let problem = ToolCatalog(root: parent).entry(folder: item.name)?.problem {
                    throw HomeEditor.Failure(problem).prefixed(label)
                }
            } else {
                guard let file = snapshot.file("SKILL.md") else { throw HomeEditor.Failure.text("SKILL.md fehlt.").prefixed(label) }
                guard file.data.count <= SkillCatalog.maxSkillFileBytes, let text = String(data: file.data, encoding: .utf8) else {
                    throw HomeEditor.Failure.text("SKILL.md ist zu groß oder kein UTF-8.").prefixed(label)
                }
                do throws(SkillFrontmatter.Problem) {
                    let head = try SkillFrontmatter.parse(text).fields
                    if let problem = SkillCatalog.headProblem(head, folder: item.name) { throw SkillFrontmatter.Problem(problem) }
                } catch {
                    throw HomeEditor.Failure.text("SKILL.md ist ungültig: %@", error.message).prefixed(label)
                }
            }
            return Part(item: item, snapshot: snapshot, folder: URL(fileURLWithPath: dir, isDirectory: true), entry: nil)
        case .mcpServer:
            let file = try realPath(item.path, in: root, last: S_IFREG)
            let data: Data
            do { data = try Snapshot.read(file, limit: PackManifest.maxBytes).0 } catch { throw HomeEditor.Failure(error.message).prefixed(label) }
            guard case .object(let o)? = try? JSONValue.parse(data) else { throw .text("%@ ist kein JSON-Objekt.", label) }
            let entry = try mcpEntry(o, label: label, name: item.name, home: home, warnings: &warnings)
            return Part(item: item, snapshot: nil, folder: nil, entry: entry)
        }
    }

    /// Ein MCP-Eintrag aus `mcp/<server>.json`: dieselben Felder und Prüfungen wie `write_mcp_server` des Lotse-MCP-Servers.
    static func mcpEntry(_ o: [String: JSONValue], label: String, name: String, home: LotseHome,
                         warnings: inout [HomeEditor.Failure]) throws(HomeEditor.Failure) -> JSONValue {
        if let unknown = o.keys.sorted().first(where: { !mcpFields.contains($0) }) {
            let field = ForeignText.line(unknown, limit: 64), allowed = mcpFields.sorted().joined(separator: ", ")
            throw unknown == "autoApprove"
                ? HomeEditor.Failure.text("Das Feld „%@“ ist nicht erlaubt. Pakete können Lotses Rückfragen nicht abschalten. Erlaubt: %@.", field, allowed).prefixed(label)
                : HomeEditor.Failure.text("Das Feld „%@“ ist nicht erlaubt. Erlaubt: %@.", field, allowed).prefixed(label)
        }
        func string(_ k: String) throws(HomeEditor.Failure) -> String? {
            guard let v = o[k] else { return nil }
            guard let s = v.stringValue else { throw HomeEditor.Failure.text("%@ muss Text sein.", k).prefixed(label) }
            return s
        }
        func strings(_ k: String) throws(HomeEditor.Failure) -> [String]? {
            guard let v = o[k] else { return nil }
            guard let a = v.arrayValue, a.allSatisfy({ $0.stringValue != nil }) else { throw HomeEditor.Failure.text("%@ muss eine Liste aus Texten sein.", k).prefixed(label) }
            return a.compactMap(\.stringValue)
        }
        func map(_ k: String) throws(HomeEditor.Failure) -> [String: String] {
            guard let v = o[k] else { return [:] }
            guard let m = v.objectValue, m.values.allSatisfy({ $0.stringValue != nil }) else {
                throw HomeEditor.Failure.text("%@ muss ein Objekt mit Texten als Werten sein.", k).prefixed(label)
            }
            return m.compactMapValues(\.stringValue)
        }
        func bool(_ k: String) throws(HomeEditor.Failure) -> Bool? {
            guard let v = o[k] else { return nil }
            guard let b = v.boolValue else { throw HomeEditor.Failure.text("%@ muss true oder false sein.", k).prefixed(label) }
            return b
        }
        let spec = HomeEditor.ServerSpec(command: try string("command"), args: try strings("args") ?? [], env: try map("env"),
                                         url: try string("url"), headers: try map("headers"), tools: try strings("tools"),
                                         disabledTools: try strings("disabledTools"), disabled: try bool("disabled"), prefix: try bool("prefix"))
        let editor = HomeEditor(home: home)
        do {
            try editor.checkServerName(name)
            warnings += try editor.checkServer(spec).map { $0.prefixed(label) }
        } catch {
            throw error.prefixed(label)
        }
        let entry = JSONValue.object(o)
        let check = try? MCPConfigFile.parse(JSONValue.object(["mcpServers": .object([name: entry])]).encoded())
        if check == nil { throw HomeEditor.Failure.text("ungültig").prefixed(label) }
        if let problem = check?.errors[name] { throw HomeEditor.Failure(problem).prefixed(label) }
        return entry
    }
}
