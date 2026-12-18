import Foundation

/// `Lotse skills …`: gibt die Agent Skills aus, die mit diesem Build ausgeliefert werden (`skills/` im Repo, in der App unter
/// `Contents/Resources/skills`), damit Coding-Agenten die zur installierten Version passende Anleitung lesen. Nur lesen, ohne
/// Oberfläche; Ausgabe englisch. `get` schreibt die Datei unverändert nach stdout (umleitbar in eine SKILL.md), Hinweise nach stderr.
public enum SkillsCommand {
    public static let usage = """
        Usage: Lotse skills <command>
          list                                    agent skills that ship with this Lotse build
          get <name> [--file <path>]              print a skill's SKILL.md, or one of its files (e.g. references/tools.md)
        Names: setup (lotse-setup), extend (lotse-extend). Install them for an agent: npx skills add baeroe/lotse
        """

    /// Kurznamen für `get`.
    static let aliases = ["setup": "lotse-setup", "extend": "lotse-extend"]

    /// `arguments`: alles nach `skills`. `root`: Ordner mit `<name>/SKILL.md`; nil, wenn der Build keinen mitbringt.
    public static func run(_ arguments: [String], root: URL?) -> PackCommand.Output {
        func fail(_ message: String) -> PackCommand.Output { .init(code: 1, stdout: "", stderr: "error: \(message)\n") }
        func usage(_ why: String? = nil) -> PackCommand.Output {
            .init(code: 2, stdout: "", stderr: (why.map { "\($0)\n" } ?? "") + Self.usage + "\n")
        }
        guard let command = arguments.first else { return usage() }
        let rest = Array(arguments.dropFirst())
        switch command {
        case "help", "-h", "--help":
            return .init(code: 0, stdout: Self.usage + "\n", stderr: "")
        case "list", "get":
            break
        default:
            return usage("Unknown command \"\(ForeignText.line(command, limit: 40))\".")
        }
        guard let root, SkillCatalog.isDirectory(root.path) else {
            return fail("This Lotse build has no bundled agent skills (expected Contents/Resources/skills in Lotse.app).")
        }
        let catalog = SkillCatalog(root: root)
        let skills = catalog.scan().filter(\.isValid)
        if command == "list" {
            guard rest.isEmpty else { return usage("list takes no arguments.") }
            let short = Dictionary(uniqueKeysWithValues: aliases.map { ($1, $0) })
            var out = ""
            for s in skills {
                out += "\(short[s.name] ?? s.name) (\(s.name))\n  \(s.description)\n"  // eigene, mitgelieferte Texte: unverändert
            }
            out += "Print one: Lotse skills get <name>\n"
            return .init(code: 0, stdout: out, stderr: "")
        }
        var name: String?, file: String?
        var i = 0
        while i < rest.count {
            if rest[i] == "--file" {
                guard i + 1 < rest.count, file == nil else { return usage("--file needs exactly one path.") }
                file = rest[i + 1]
                i += 2
            } else if name == nil, !rest[i].hasPrefix("-") {
                name = rest[i]
                i += 1
            } else {
                return usage("Unexpected argument \"\(ForeignText.line(rest[i], limit: 40))\".")
            }
        }
        guard let name else { return usage("get needs a skill name.") }
        let folder = aliases[name] ?? name
        guard SkillCatalog.validName(folder), let entry = skills.first(where: { $0.name == folder }),
              let dir = SkillCatalog.canonical(entry.path.path) else {
            let known = skills.map { s in aliases.first { $0.value == s.name }.map { "\($0.key) (\(s.name))" } ?? s.name }
            return fail("Unknown skill \"\(ForeignText.line(name, limit: 64))\". Available: \(known.joined(separator: ", ")).")
        }
        let path = file ?? "SKILL.md"
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("~"), !path.contains("\0"), !parts.contains("..") else {
            return fail("--file must be a path inside the skill, e.g. references/tools.md (no \"..\", not absolute).")
        }
        let shown = ForeignText.line(path, limit: 80)
        let data: Data, size: Int
        do {
            (data, size) = try SkillCatalog.readInside(path, dir: dir, limit: SkillCatalog.maxSkillFileBytes)
        } catch {
            switch error {
            case .missing: return fail("\"\(shown)\" does not exist in \(folder). Without --file, get lists the skill's files.")
            case .outside: return fail("\"\(shown)\" is outside the skill.")
            case .notFile: return fail("\"\(shown)\" is not a file.")
            case .hardlink, .unreadable: return fail("\"\(shown)\" is not readable.")
            }
        }
        guard size <= SkillCatalog.maxSkillFileBytes, let text = SkillCatalog.utf8(data) else {
            return fail("\"\(shown)\" is not a text file of at most \(SkillCatalog.maxSkillFileBytes / 1024) KB.")
        }
        var hint = ""
        if file == nil {
            let files = SkillCatalog.listing(dir)
            if !files.isEmpty {
                hint = "Files of \(folder), print with: Lotse skills get \(name) --file <path>\n" + files.joined(separator: "\n") + "\n"
            }
        }
        return .init(code: 0, stdout: text, stderr: hint)
    }

    /// Wo die mitgelieferten Skills liegen: in der App `Contents/Resources/skills` (`scripts/bundle.sh`). Ein Binary aus
    /// `swift build` hat kein Bundle; dann der Ordner `skills/` des Quellbaums, in dem das Binary liegt (bis 5 Ebenen über
    /// ihm ein Ordner mit `Package.swift` und `skills/`).
    public static func bundledRoot(resources: URL?, executable: URL) -> URL? {
        if let resources, SkillCatalog.isDirectory(resources.appendingPathComponent("skills").path) {
            return resources.appendingPathComponent("skills", isDirectory: true)
        }
        var dir = executable.resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<5 {
            let skills = dir.appendingPathComponent("skills", isDirectory: true)
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent("Package.swift").path),
               SkillCatalog.isDirectory(skills.path) {
                return skills
            }
            dir.deleteLastPathComponent()
        }
        return nil
    }
}
