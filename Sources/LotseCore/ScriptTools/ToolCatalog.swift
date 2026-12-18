import Foundation
import os

/// Ein Ordner im Tool-Verzeichnis, gültig (mit Kopf und Skript) oder mit Grund, warum nicht.
public struct ToolEntry: Equatable, Sendable, Identifiable {
    public var id: String { name }
    /// Ordnername; bei einem gültigen Tool auch sein `name`.
    public let name: String
    /// `<root>/<name>`, wie er im Verzeichnis steht.
    public let path: URL
    /// Ziel, wenn der Ordner eine Verknüpfung ist.
    public let linkTarget: URL?
    public let manifest: ToolManifest?
    public let problem: String?
    public var isValid: Bool { problem == nil && manifest != nil }
    public var description: String { manifest?.description ?? "" }

    public init(name: String, path: URL, linkTarget: URL? = nil, manifest: ToolManifest? = nil, problem: String? = nil) {
        self.name = name; self.path = path; self.linkTarget = linkTarget; self.manifest = manifest; self.problem = problem
    }
}

/// Eigene Skript-Tools aus `<root>/<name>/TOOL.md` plus Skript (Toolkit-Design, „Eigene Tools“). Regeln wie beim Skill-Katalog:
/// Ordner dürfen Verknüpfungen sein, TOOL.md wird über einen Deskriptor gelesen (regulär, ein Name, im Ordner), höchstens
/// 64 KB. Das Skript (`run`, Standard run.sh) muss nach dem Auflösen im Ordner liegen, regulär, mit einem Namen und
/// ausführbar sein. Liest bei jedem Aufruf neu von der Platte; ob ein Tool bestätigt ist, entscheidet `ApprovedState`.
public struct ToolCatalog: Sendable {
    public static let manifestFile = "TOOL.md"
    public static let maxManifestBytes = 64 * 1024

    public static var defaultRoot: URL { LotseHome.current.toolsDirectory }
    private static let log = Logger(subsystem: "dev.hauss.lotse", category: "tools")

    public let root: URL

    public init(root: URL = ToolCatalog.defaultRoot) { self.root = root }

    /// Alle Ordner (versteckte und einfache Dateien übergangen), nach Name sortiert.
    public func scan() -> [ToolEntry] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted().compactMap { entry(folder: $0, listing: true) }
    }

    public static func logProblems(_ entries: [ToolEntry]) {
        for e in entries {
            if let problem = e.problem { log.error("Tool \(e.name, privacy: .public) übersprungen: \(problem, privacy: .public)") }
        }
    }

    /// Ein Ordner; nil, wenn es kein Ordner ist und `listing` gilt (einfache Dateien im Verzeichnis).
    public func entry(folder: String, listing: Bool = false) -> ToolEntry? {
        let path = root.appendingPathComponent(folder, isDirectory: true)
        let isLink = (try? FileManager.default.destinationOfSymbolicLink(atPath: path.path)) != nil
        guard let dir = SkillCatalog.canonical(path.path) else {
            if isLink { return ToolEntry(name: folder, path: path, problem: L("Verknüpfung ins Leere")) }
            return listing ? nil : ToolEntry(name: folder, path: path, problem: L("Ordner fehlt"))
        }
        let target = isLink ? URL(fileURLWithPath: dir, isDirectory: true) : nil
        guard SkillCatalog.isDirectory(dir) else {
            return listing && !isLink ? nil : ToolEntry(name: folder, path: path, linkTarget: target, problem: L("Kein Ordner"))
        }
        func invalid(_ problem: String, _ manifest: ToolManifest? = nil) -> ToolEntry {
            ToolEntry(name: folder, path: path, linkTarget: target, manifest: manifest, problem: problem)
        }
        guard SkillCatalog.validName(folder) else {
            return invalid(L("Ordnername ungültig: nur a-z, 0-9 und einzelne „-“, nicht am Anfang oder Ende, höchstens %@ Zeichen", "\(SkillCatalog.maxNameLength)"))
        }
        let manifest: ToolManifest
        do { manifest = try Self.manifest(in: dir, folder: folder) } catch { return invalid(error.message) }
        if let problem = Self.scriptProblem(manifest.run, dir: dir) { return invalid(problem, manifest) }
        return ToolEntry(name: folder, path: path, linkTarget: target, manifest: manifest)
    }

    static func manifest(in dir: String, folder: String) throws(ToolManifest.Problem) -> ToolManifest {
        let data: Data, size: Int
        do {
            (data, size) = try SkillCatalog.readInside(manifestFile, dir: dir, limit: maxManifestBytes)
        } catch {
            switch error {
            case .missing: throw .init(L("TOOL.md fehlt"))
            case .outside: throw .init(L("TOOL.md liegt außerhalb des Tool-Ordners"))
            case .notFile: throw .init(L("TOOL.md ist keine Datei"))
            case .hardlink: throw .init(L("TOOL.md ist ein Hardlink"))
            case .unreadable: throw .init(L("TOOL.md ist nicht lesbar"))
            }
        }
        guard size <= maxManifestBytes else { throw .init(L("TOOL.md zu groß (höchstens %@)", "\(SkillCatalog.size(maxManifestBytes))")) }
        guard let text = SkillCatalog.utf8(data) else { throw .init(L("TOOL.md ist kein UTF-8-Text")) }
        return try ToolManifest.parse(text, folder: folder)
    }

    /// Grund, warum das Skript nicht taugt; nil, wenn es eine reguläre, ausführbare Datei mit einem Namen im Ordner ist.
    static func scriptProblem(_ run: String, dir: String) -> String? {
        switch executable(run, dir: dir) {
        case .success: nil
        case .failure(let f): f.message
        }
    }

    /// Aufgelöster Pfad des Skripts im aufgelösten Ordner `dir`, am offenen Deskriptor geprüft (wie `SkillCatalog.readInside`).
    static func executable(_ run: String, dir: String) -> Result<String, ScriptToolFailure> {
        let shown = ForeignText.line(run, limit: 80)
        guard ToolManifest.validRunPath(run) else { return .failure(.init(L("Skript „%@“: kein Pfad im Tool-Ordner", shown), model: "Script \"\(shown)\" is not a path inside the tool folder.")) }
        guard let path = SkillCatalog.canonical(dir + "/" + run) else { return .failure(.init(L("Skript „%@“ fehlt", shown), model: "Script \"\(shown)\" is missing.")) }
        guard SkillCatalog.inside(path, dir) else { return .failure(.init(L("Skript „%@“ liegt außerhalb des Tool-Ordners", shown), model: "Script \"\(shown)\" is outside the tool folder.")) }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return .failure(.init(L("Skript „%@“ ist nicht lesbar", shown), model: "Script \"\(shown)\" is not readable.")) }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { return .failure(.init(L("Skript „%@“ ist nicht lesbar", shown), model: "Script \"\(shown)\" is not readable.")) }
        guard st.st_mode & S_IFMT == S_IFREG else { return .failure(.init(L("Skript „%@“ ist keine Datei", shown), model: "Script \"\(shown)\" is not a file.")) }
        guard st.st_nlink == 1 else { return .failure(.init(L("Skript „%@“ ist ein Hardlink", shown), model: "Script \"\(shown)\" is a hard link.")) }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) != -1,
              SkillCatalog.inside(String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self), dir) else {
            return .failure(.init(L("Skript „%@“ liegt außerhalb des Tool-Ordners", shown), model: "Script \"\(shown)\" is outside the tool folder."))
        }
        guard st.st_mode & S_IXUSR != 0 else {
            return .failure(.init(L("Skript „%@“ ist nicht ausführbar (chmod +x %@)", shown, shown),
                                    model: "Script \"\(shown)\" is not executable (chmod +x \(shown))."))
        }
        return .success(path)
    }

    /// Für den Lauf: aufgelöster Ordner und Skript eines gültigen Tools.
    func launchPaths(_ entry: ToolEntry) -> Result<(dir: String, script: String), ScriptToolFailure> {
        guard let manifest = entry.manifest, entry.isValid, let dir = SkillCatalog.canonical(entry.path.path) else {
            return .failure(.init(L("Tool „%@“ ist nicht gültig.", entry.name), model: "Tool \"\(entry.name)\" is not valid."))
        }
        return Self.executable(manifest.run, dir: dir).map { (dir, $0) }
    }

    // MARK: Vorlage

    /// Legt `<root>/<name>/` mit TOOL.md und ausführbarem run.sh an (Reiter „Neues Tool…“): Name `roll-dice`, bei Belegung
    /// `roll-dice-2` usw. Über `HomeTarget`/`SafeFS` (daneben bauen, dann exklusiv umbenennen): nie über eine Verknüpfung, nie
    /// in einen verknüpften `tools/`-Bereich, nie über etwas, das dort inzwischen liegt. `root` muss `<zuhause>/tools` sein.
    /// Das neue Tool wartet wie jedes andere auf Bestätigung. Liefert den Ordner; Fehler als `HomeEditor.Failure`.
    public func createTemplate() throws(HomeEditor.Failure) -> URL {
        guard root.lastPathComponent == HomeTarget.Area.tools.rawValue else { throw HomeTarget.areaFailure(.tools) }
        let home = LotseHome(root: root.deletingLastPathComponent())
        var n = 1
        var name = Self.templateName
        var target = try HomeTarget.resolve(.tools, name, home: home, create: true)
        while target.entry != .missing {
            guard n < 1000 else { throw .text("Es gibt schon %lld Vorlagen „%@“; benenne oder lösche einige, dann geht es wieder.", n, Self.templateName) }
            n += 1
            name = "\(Self.templateName)-\(n)"
            target = try HomeTarget.resolve(.tools, name, home: home)
        }
        try target.replace(with: [
            SnapshotFile(path: Self.manifestFile, data: Data(Self.templateManifest(name).utf8)),
            SnapshotFile(path: ToolManifest.defaultRun, data: Data(Self.templateScript.utf8), executable: true),
        ])
        return target.url
    }

    static let templateName = "roll-dice"

    static func templateManifest(_ name: String) -> String {
        """
        ---
        name: \(name)
        description: Rolls a number from 1 to the number of sides. Use it when the user wants to roll a die.
        args:
          sides: {type: integer, description: Number of sides of the die, default: 6, minimum: 2, maximum: 100}
        confirm: ask     # ask, announce or never (silent)
        timeout: 10      # seconds, at most 300
        readonly: true   # only reads, changes nothing
        ---
        Template from Lotse. Only description and args go to the model; this text is for you.

        Lotse runs run.sh directly (no shell line), in the folder of the tool, with the arguments as
        `--sides 6` and as the environment variable LOTSE_ARG_SIDES. What the script writes to stdout is the
        result; an exit code other than 0 reports an error (with stderr).

        Every change to this folder has to be approved in Lotse before the tool runs again.
        So do not write data into this folder.

        """
    }

    static let templateScript = """
        #!/bin/sh
        # Rolls a number from 1 to LOTSE_ARG_SIDES (default 6 from TOOL.md).
        sides="${LOTSE_ARG_SIDES:-6}"
        number=$(awk -v n="$sides" 'BEGIN { srand(); print int(rand() * n) + 1 }')
        echo "Rolled: $number (die with $sides sides)"

        """
}
