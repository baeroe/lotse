import Foundation

/// Eine Datei eines bestätigbaren Inhalts: relativer Pfad, Inhalt, Ausführbar-Bit.
public struct SnapshotFile: Equatable, Sendable {
    public let path: String
    public let data: Data
    public let executable: Bool

    public init(path: String, data: Data, executable: Bool = false) {
        self.path = path; self.data = data; self.executable = executable
    }
}

/// Warum ein Inhalt nicht gelesen (und damit nicht bestätigt) werden kann.
public struct SnapshotProblem: Error, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
}

/// Inhalt eines Eintrags im bestätigten Stand (eigene Anweisungen, ein MCP-Server-Eintrag, ein Skill-Ordner, später ein
/// Tool-Ordner): alle regulären Dateien, nach Pfad sortiert. Der Hash deckt Pfade, Inhalt und Ausführbar-Bit ab.
public struct Snapshot: Equatable, Sendable {
    /// Grenzen je Eintrag; darüber ist er ungültig (Skills und Tools sind Anleitungen und kleine Skripte, keine Datenablagen).
    public static let maxFiles = 1000
    public static let maxBytes = 16 * 1024 * 1024
    /// Finder-Metadaten zählen nicht: sie ändern sich beim bloßen Ansehen, und `skill` liest sie nie (Binärdaten).
    static let ignoredNames: Set<String> = [".DS_Store"]

    public let files: [SnapshotFile]

    public init(files: [SnapshotFile]) { self.files = files.sorted { $0.path < $1.path } }

    /// Eine einzelne Datei (Anweisungen, Server-Eintrag).
    public static func single(_ name: String, _ data: Data) -> Snapshot { Snapshot(files: [SnapshotFile(path: name, data: data)]) }

    /// SHA-256 als Hex über eine feste Folge: Kennung, dann je Datei Pfad, Ausführbar-Bit, Länge und Inhalt.
    public var hash: String {
        var h = SHA256()
        h.update("lotse-snapshot-v1\n")
        for f in files {
            h.update("\(f.path)\u{0}\(f.executable ? "x" : "-")\u{0}\(f.data.count)\u{0}")
            h.update(f.data)
        }
        return h.finalize()
    }

    public var hasExecutable: Bool { files.contains { $0.executable } }
    public var byteCount: Int { files.reduce(0) { $0 + $1.data.count } }
    public func file(_ path: String) -> SnapshotFile? { files.first { $0.path == path } }

    // MARK: Lesen

    /// Alle regulären Dateien unter `url` (der Ordner selbst darf eine Verknüpfung sein). Verknüpfungen darin zählen mit dem
    /// Inhalt ihres Ziels, das nach dem Auflösen im Ordner liegen muss; zeigt eine hinaus oder ins Leere, ist der Ordner
    /// ungültig. Verknüpfungen auf Ordner im Ordner werden übergangen (ihr Inhalt zählt dort, wo er liegt); FIFOs und Geräte auch.
    /// `skipping`: Namen in der obersten Ebene, die nicht zählen (Pakete: `.git` eines Skills im Wurzelordner des Repos).
    /// `maxFiles`/`maxBytes`: engere Grenzen (Pakete).
    public static func folder(_ url: URL, skipping: Set<String> = [], maxFiles: Int = Snapshot.maxFiles,
                              maxBytes: Int = Snapshot.maxBytes) throws(SnapshotProblem) -> Snapshot {
        guard let root = SkillCatalog.canonical(url.path) else { throw SnapshotProblem(ApprovalTexts.problemMissing) }
        guard SkillCatalog.isDirectory(root) else { throw SnapshotProblem(ApprovalTexts.problemNotFolder) }
        guard let walk = FileManager.default.enumerator(atPath: root) else { throw SnapshotProblem(ApprovalTexts.problemUnreadable) }
        var files: [SnapshotFile] = [], bytes = 0
        while let item = walk.nextObject() as? String {
            let name = (item as NSString).lastPathComponent
            if skipping.contains(item) {
                walk.skipDescendants()
                continue
            }
            if ignoredNames.contains(name) { continue }
            let full = root + "/" + item
            var st = stat()
            guard lstat(full, &st) == 0 else { throw SnapshotProblem(ApprovalTexts.problemUnreadable) }
            var target = full
            switch st.st_mode & S_IFMT {
            case S_IFDIR: continue
            case S_IFREG: break
            case S_IFLNK:
                guard let resolved = SkillCatalog.canonical(full) else {
                    throw SnapshotProblem(ApprovalTexts.problemDanglingLink(ForeignText.line(item, limit: 120)))
                }
                guard SkillCatalog.inside(resolved, root) else {
                    throw SnapshotProblem(ApprovalTexts.problemLinkOutside(ForeignText.line(item, limit: 120)))
                }
                if SkillCatalog.isDirectory(resolved) { continue }
                target = resolved
            default: continue
            }
            guard files.count < maxFiles else { throw SnapshotProblem(ApprovalTexts.problemTooManyFiles(maxFiles)) }
            let (data, executable) = try read(target, limit: maxBytes - bytes, shownLimit: maxBytes)
            bytes += data.count
            files.append(SnapshotFile(path: item, data: data, executable: executable))
        }
        return Snapshot(files: files)
    }

    /// Eine reguläre Datei (Verknüpfungen werden verfolgt), ohne zu blockieren, höchstens `limit` Bytes.
    static func read(_ path: String, limit: Int, shownLimit: Int = Snapshot.maxBytes) throws(SnapshotProblem) -> (Data, Bool) {
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw SnapshotProblem(ApprovalTexts.problemUnreadable) }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw SnapshotProblem(ApprovalTexts.problemUnreadable) }
        guard st.st_mode & S_IFMT == S_IFREG else { throw SnapshotProblem(ApprovalTexts.problemNotFile) }
        guard Int(st.st_size) <= limit else { throw SnapshotProblem(ApprovalTexts.problemTooLarge(shownLimit)) }
        var data = Data(), chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw SnapshotProblem(ApprovalTexts.problemUnreadable)
            }
            if n == 0 { break }
            data.append(chunk, count: n)
            guard data.count <= limit else { throw SnapshotProblem(ApprovalTexts.problemTooLarge(shownLimit)) }
        }
        return (data, st.st_mode & 0o111 != 0)
    }

    // MARK: Schreiben

    /// Legt die Dateien unter `dir` an (Ordner 0700, Dateien 0600 bzw. 0700 mit Ausführbar-Bit); `dir` darf noch nicht existieren.
    func write(into dir: URL) throws {
        try Self.makeDirectory(dir)
        for f in files {
            let parts = f.path.split(separator: "/").map(String.init)
            guard !parts.isEmpty, !parts.contains(".."), !parts.contains("."), !f.path.hasPrefix("/") else {
                throw SnapshotProblem(ApprovalTexts.problemUnreadable)
            }
            var parent = dir
            for p in parts.dropLast() {
                parent = parent.appendingPathComponent(p, isDirectory: true)
                if !FileManager.default.fileExists(atPath: parent.path) { try Self.makeDirectory(parent) }
            }
            try Self.writeFile(f.data, to: parent.appendingPathComponent(parts[parts.count - 1]), mode: f.executable ? 0o700 : 0o600)
        }
    }

    static func makeDirectory(_ url: URL) throws {
        guard mkdir(url.path, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        chmod(url.path, 0o700) // umask
    }

    /// Neu anlegen (nie über eine vorhandene Datei oder Verknüpfung hinweg), mit Rechten von Anfang an.
    static func writeFile(_ data: Data, to url: URL, mode: mode_t) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard fchmod(fd, mode) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try handle.write(contentsOf: data)
        try handle.close()
    }

    /// Ersetzt `url` atomar durch eine Datei mit `data` (Zwischendatei daneben mit 0600, dann `rename`); eine Verknüpfung an
    /// `url` wird ersetzt, nicht verfolgt.
    public static func replaceFile(_ url: URL, with data: Data, mode: mode_t = 0o600) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        do {
            try writeFile(data, to: tmp, mode: mode)
            guard rename(tmp.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            unlink(tmp.path)
            throw error
        }
    }
}
