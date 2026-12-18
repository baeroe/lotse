import Foundation
import os

/// Ein Ordner im Skill-Verzeichnis, gültig oder mit Grund, warum nicht.
public struct SkillEntry: Equatable, Sendable, Identifiable {
    public var id: String { name }
    /// Ordnername; bei einer gültigen Skill auch ihr `name`.
    public let name: String
    /// `<root>/<name>`, wie er im Verzeichnis steht.
    public let path: URL
    /// Ziel, wenn der Ordner eine Verknüpfung ist.
    public let linkTarget: URL?
    /// Ohne Unsichtbares (`ChangeText.cleaned`); leer, wenn der Kopf nicht lesbar war.
    public let description: String
    public let problem: String?
    public var isValid: Bool { problem == nil }

    public init(name: String, path: URL, linkTarget: URL? = nil, description: String = "", problem: String? = nil) {
        self.name = name; self.path = path; self.linkTarget = linkTarget; self.description = description; self.problem = problem
    }
}

/// Grund, warum `skill` nichts liefert; geht als Fehlertext an das Modell.
public struct SkillFailure: Error, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
}

/// Skills nach dem Agent-Skills-Standard aus `<root>/<name>/SKILL.md` (Sprachassistent-Design, Skills). Skill-Ordner dürfen
/// Verknüpfungen sein; jede Datei, die gelesen wird, muss nach dem Auflösen aller Verknüpfungen im (aufgelösten) Skill-Ordner
/// liegen und eine reguläre Datei sein. Nichts wird ausgeführt. Liest bei jedem Aufruf neu von der Platte.
public struct SkillCatalog: Sendable {
    public static let maxSkillFileBytes = 256 * 1024
    /// Höchstens so viel Text liefert `skill` auf einmal (SKILL.md ohne Kopf oder eine Datei daneben).
    public static let maxReadBytes = 64 * 1024
    public static let maxNameLength = 64
    public static let maxDescriptionLength = 1024
    /// Unterordner, deren Dateien `skill(name)` auflistet.
    public static let listedFolders = ["references", "assets", "scripts"]
    static let maxListed = 50
    static let maxDepth = 3
    static let maxVisited = 500

    /// Lotses eigenes Verzeichnis (`LotseHome`, sonst `~/.lotse/skills`): Lotse ist kein Coding-Agent, Skills verlinkt man
    /// gezielt hierher (Format bleibt der Standard).
    public static var defaultRoot: URL { LotseHome.current.skillsDirectory }

    private static let log = Logger(subsystem: "dev.hauss.lotse", category: "skills")

    public let root: URL

    public init(root: URL = SkillCatalog.defaultRoot) { self.root = root }

    /// Alle Ordner (versteckte und einfache Dateien übergangen), nach Name sortiert.
    public func scan() -> [SkillEntry] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted().compactMap { entry(folder: $0, listing: true) }
    }

    /// Die gültigen, eingeschalteten Skills in Katalog-Reihenfolge; Namen ohne gültigen Ordner fallen weg.
    public func active(_ names: [String]) -> [SkillEntry] {
        let wanted = Set(names)
        return scan().filter { $0.isValid && wanted.contains($0.name) }
    }

    /// Ungültige Skills ins Systemlog, je mit Grund.
    public static func logProblems(_ entries: [SkillEntry]) {
        for e in entries {
            if let problem = e.problem {
                log.error("Skill \(e.name, privacy: .public) übersprungen: \(problem, privacy: .public)")
            }
        }
    }

    /// Ein Ordner; nil, wenn es kein Ordner (und keine Verknüpfung) ist und `listing` gilt (einfache Dateien im Verzeichnis).
    func entry(folder: String, listing: Bool = false) -> SkillEntry? {
        let path = root.appendingPathComponent(folder, isDirectory: true)
        let isLink = (try? FileManager.default.destinationOfSymbolicLink(atPath: path.path)) != nil
        guard let dir = Self.canonical(path.path) else {
            if isLink { return SkillEntry(name: folder, path: path, problem: L("Verknüpfung ins Leere")) }
            return listing ? nil : SkillEntry(name: folder, path: path, problem: L("Ordner fehlt"))
        }
        let target = isLink ? URL(fileURLWithPath: dir, isDirectory: true) : nil
        guard Self.isDirectory(dir) else {
            return listing && !isLink ? nil : SkillEntry(name: folder, path: path, linkTarget: target, problem: L("Kein Ordner"))
        }
        func invalid(_ problem: String, _ description: String = "") -> SkillEntry {
            SkillEntry(name: folder, path: path, linkTarget: target, description: description, problem: problem)
        }
        guard Self.validName(folder) else {
            return invalid(L("Ordnername ungültig: nur a-z, 0-9 und einzelne „-“, nicht am Anfang oder Ende, höchstens %@ Zeichen", "\(Self.maxNameLength)"))
        }
        let head: [String: String]
        do {
            head = try Self.skillFile(in: dir).fields
        } catch {
            return invalid(error.message)
        }
        let description = ChangeText.cleaned(head["description"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = Self.headProblem(head, folder: folder) { return invalid(problem, description) }
        return SkillEntry(name: folder, path: path, linkTarget: target, description: description)
    }

    /// Prüft den Kopf einer SKILL.md für den Ordner `folder` (`name` = Ordnername, `description` vorhanden und nicht zu lang);
    /// nil, wenn er taugt. Auch für den Lotse-MCP-Server, der vor dem Schreiben gleich prüft.
    static func headProblem(_ head: [String: String], folder: String) -> String? {
        let description = ChangeText.cleaned(head["description"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let name = head["name"], !name.isEmpty else { return L("name fehlt im Kopf") }
        guard name == folder else {
            return L("name „%@“ passt nicht zum Ordnernamen", "\(ChangeText.visible(String(name.prefix(Self.maxNameLength))))")
        }
        guard !description.isEmpty else { return L("description fehlt im Kopf") }
        let length = (head["description"] ?? "").count
        guard length <= Self.maxDescriptionLength else {
            return L("description zu lang (%@ Zeichen, höchstens %@)", "\(length)", "\(Self.maxDescriptionLength)")
        }
        return nil
    }

    /// Für `skill(name)`: SKILL.md ohne Kopf, dazu die Dateien unter `references/`, `assets/`, `scripts/` mit Größe.
    public func document(_ name: String) throws(SkillFailure) -> String {
        let dir = try validDirectory(name)
        let body: String
        do { body = try Self.skillFile(in: dir).body } catch { throw SkillFailure(error.message) }
        var text = Self.cut(ChangeText.cleaned(body).trimmingCharacters(in: .whitespacesAndNewlines))
        let files = Self.listing(dir)
        if !files.isEmpty {
            text += "\n\nFiles of this skill, readable with skill(name: \"\(name)\", file: \"<path>\"); you cannot run scripts:\n"
            text += files.joined(separator: "\n")
        }
        return text
    }

    /// Für `skill(name, file)`: eine Textdatei im Skill-Ordner (relativer Pfad, nach Auflösen innerhalb, regulär, UTF-8).
    public func file(_ name: String, path: String) throws(SkillFailure) -> String {
        let dir = try validDirectory(name)
        let shown = ForeignText.line(path, limit: 80)
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("~"), !path.contains("\0"), !parts.contains("..") else {
            throw SkillFailure("file must be a path inside the skill, e.g. references/guide.md (no \"..\", not absolute). Call skill with only the name to see its files.")
        }
        let data: Data, size: Int
        do {
            (data, size) = try Self.readInside(path, dir: dir, limit: Self.maxReadBytes)
        } catch {
            switch error {
            case .missing: throw SkillFailure("\"\(shown)\" does not exist in this skill. Call skill with only the name to see its files.")
            case .outside: throw SkillFailure("\"\(shown)\" is outside the skill.")
            case .notFile: throw SkillFailure("\"\(shown)\" is not a file.")
            case .hardlink: throw SkillFailure("\"\(shown)\" is a hard link; only files with a single name are read.")
            case .unreadable: throw SkillFailure("\"\(shown)\" is not readable.")
            }
        }
        guard let text = Self.utf8(data) else { throw SkillFailure("\"\(shown)\" is not a text file (UTF-8).") }
        var out = ChangeText.cleaned(text)
        if size > data.count { out += "\n[Truncated: the first \(Self.size(data.count)) of \(Self.size(size)).]" }
        return out
    }

    // MARK: Lesen

    private func validDirectory(_ name: String) throws(SkillFailure) -> String {
        guard let e = entry(folder: name), e.isValid, let dir = Self.canonical(e.path.path) else {
            throw SkillFailure("Skill \"\(ForeignText.line(name, limit: 64))\" is not readable.")
        }
        return dir
    }

    /// SKILL.md im aufgelösten Ordner `dir`: geprüft, gelesen und zerlegt.
    static func skillFile(in dir: String) throws(SkillFrontmatter.Problem) -> (fields: [String: String], body: String) {
        let data: Data, size: Int
        do {
            (data, size) = try readInside("SKILL.md", dir: dir, limit: maxSkillFileBytes)
        } catch {
            switch error {
            case .missing: throw .init(L("SKILL.md fehlt"))
            case .outside: throw .init(L("SKILL.md liegt außerhalb des Skill-Ordners"))
            case .notFile: throw .init(L("SKILL.md ist keine Datei"))
            case .hardlink: throw .init(L("SKILL.md ist ein Hardlink"))
            case .unreadable: throw .init(L("SKILL.md ist nicht lesbar"))
            }
        }
        guard size <= maxSkillFileBytes else { throw .init(L("SKILL.md zu groß (%@, höchstens %@)", "\(Self.size(size))", "\(Self.size(maxSkillFileBytes))")) }
        guard let text = utf8(data) else { throw .init(L("SKILL.md ist kein UTF-8-Text")) }
        return try SkillFrontmatter.parse(text)
    }

    /// „- references/x.md (1,2 KB)“ je Datei unter den aufgelisteten Ordnern, die nach dem Auflösen drin liegt, regulär ist und
    /// nur einen Namen hat. Begrenzt: höchstens `maxDepth` Ebenen und `maxVisited` Einträge je Ordner, `maxListed` Zeilen; Namen
    /// bereinigt (`ChangeText.cleaned`, dann `ForeignText.line`).
    static func listing(_ dir: String) -> [String] {
        var files: [(path: String, bytes: Int)] = []
        var incomplete = false
        for folder in listedFolders {
            guard let sub = canonical(dir + "/" + folder), inside(sub, dir), isDirectory(sub),
                  let walk = FileManager.default.enumerator(atPath: sub) else { continue }
            var visited = 0
            while let item = walk.nextObject() as? String {
                visited += 1
                if visited > maxVisited { incomplete = true; break }
                if walk.level >= maxDepth { walk.skipDescendants() }
                guard let file = canonical(sub + "/" + item), inside(file, dir),
                      let attrs = try? FileManager.default.attributesOfItem(atPath: file),
                      attrs[.type] as? FileAttributeType == .typeRegular, (attrs[.referenceCount] as? Int) == 1 else { continue }
                files.append((folder + "/" + item, attrs[.size] as? Int ?? 0))
            }
        }
        files.sort { $0.path < $1.path }
        var out = files.prefix(maxListed).map { "- \(ForeignText.line(ChangeText.cleaned($0.path), limit: 120)) (\(size($0.bytes)))" }
        let more = files.count - min(files.count, maxListed)
        if incomplete {
            out.append("- … and more (not all counted)")
        } else if more > 0 {
            out.append("- … and \(more) more")
        }
        return out
    }

    enum ReadProblem: Error { case missing, outside, notFile, hardlink, unreadable }

    /// Liest `relative` im aufgelösten Skill-Ordner `dir` über einen Deskriptor: ohne Verknüpfung am Ende (`O_NOFOLLOW`), ohne
    /// zu blockieren (FIFO), dann am offenen Deskriptor geprüft (regulär, genau ein Name, `F_GETPATH` im Ordner). So hilft kein
    /// Tausch zwischen Prüfen und Öffnen, kein Hardlink auf eine Datei draußen und keine FIFO. Höchstens `limit` Bytes und
    /// die ganze Größe.
    static func readInside(_ relative: String, dir: String, limit: Int) throws(ReadProblem) -> (Data, Int) {
        guard let path = canonical(dir + "/" + relative) else { throw .missing }
        guard inside(path, dir) else { throw .outside }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw errno == ELOOP ? .outside : errno == ENOENT ? .missing : .unreadable }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw .unreadable }
        guard st.st_mode & S_IFMT == S_IFREG else { throw .notFile }
        guard st.st_nlink == 1 else { throw .hardlink }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) != -1 else { throw .unreadable }
        guard inside(String(cString: buffer), dir) else { throw .outside }
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while data.count < limit {
            let n = read(fd, &chunk, min(chunk.count, limit - data.count))
            if n < 0 {
                if errno == EINTR { continue }
                throw .unreadable
            }
            if n == 0 { break }
            data.append(chunk, count: n)
        }
        return (data, Int(st.st_size))
    }

    /// UTF-8 ohne Nullbytes; ein beim Kürzen zerschnittenes Zeichen am Ende fällt weg.
    static func utf8(_ data: Data) -> String? {
        guard !data.contains(0) else { return nil }
        for drop in 0...min(3, data.count) {
            if let s = String(data: data.dropLast(drop), encoding: .utf8) { return s }
        }
        return nil
    }

    /// Text auf `maxReadBytes` gekürzt, mit Hinweis.
    static func cut(_ text: String) -> String {
        let total = text.utf8.count
        guard total > maxReadBytes else { return text }
        var out = "", used = 0
        for c in text {
            let n = String(c).utf8.count
            if used + n > maxReadBytes { break }
            out.append(c)
            used += n
        }
        return out + "\n[Truncated: the first \(size(used)) of \(size(total)).]"
    }

    static func size(_ bytes: Int) -> String {
        guard bytes >= 1024 else { return "\(bytes) B" }
        let kb = Double(bytes) / 1024
        return (kb < 10 ? String(format: "%.1f", kb) : String(Int(kb.rounded()))) + " KB"  // fürs Modell, englisch
    }

    /// a-z, 0-9 und einzelne „-“, nicht am Anfang oder Ende, 1 bis 64 Zeichen.
    static func validName(_ s: String) -> Bool {
        guard (1...maxNameLength).contains(s.count), !s.hasPrefix("-"), !s.hasSuffix("-"), !s.contains("--") else { return false }
        return s.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }

    // MARK: Pfade

    /// Ganz aufgelöster, absoluter Pfad (alle Verknüpfungen, `..`); nil, wenn es ihn nicht gibt.
    static func canonical(_ path: String) -> String? {
        guard let p = realpath(path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
    }

    static func inside(_ path: String, _ dir: String) -> Bool { path.hasPrefix(dir.hasSuffix("/") ? dir : dir + "/") }

    static func isDirectory(_ path: String) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType) == .typeDirectory
    }

}
