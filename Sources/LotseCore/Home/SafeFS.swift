import Foundation

/// Dateisystem-Aufrufe, die keiner Verknüpfung auf dem Weg folgen (V2 Aufgabe 11, Fix-Runde 2). Pfade sind aufgelöste absolute
/// Pfade (das Zuhause über `realpath`); der Kern lehnt jeden Aufruf ab, auf dessen Weg inzwischen doch eine Verknüpfung liegt
/// (`…NOFOLLOW_ANY`, sonst `ELOOP`). Wer `tools/` zwischen Prüfen und Handeln gegen eine Verknüpfung tauscht, erreicht damit
/// nichts außerhalb. Die letzte Stelle selbst wird nie verfolgt: Löschen oder Umbenennen trifft die Verknüpfung, nicht ihr Ziel.
/// Ordnerbäume werden über Deskriptoren gelöscht und geschrieben (`openat` mit `O_NOFOLLOW` auf jeder Ebene).
enum SafeFS {
    struct Failure: Error, Equatable {
        let code: Int32
        /// Englisch (`strerror`), für CLI, MCP und Protokoll.
        var text: String { String(cString: strerror(code)) }
        /// In der Sprache der Oberfläche, für Reiter und Fenster.
        var localizedText: String {
            switch code {
            case ELOOP: L("Auf dem Weg liegt eine Verknüpfung")
            case EACCES, EPERM: L("Keine Berechtigung")
            case ENOENT: L("Nicht vorhanden")
            case EEXIST: L("Gibt es schon")
            case ENOTEMPTY: L("Der Ordner ist nicht leer")
            case ENOSPC: L("Kein Speicherplatz mehr")
            case EROFS: L("Das Volume ist schreibgeschützt")
            case ENOTDIR: L("Kein Ordner")
            case EINVAL: L("Ungültiger Name oder Pfad")
            case EBUSY: L("Wird gerade benutzt")
            default: L("Systemfehler %lld", Int(code))
            }
        }
        static var last: Failure { Failure(code: errno) }
    }

    enum Entry: Equatable {
        case missing
        case link
        case directory
        case file
        case other
    }

    /// Was an `path` liegt (die letzte Stelle nicht verfolgt). Nicht erreichbar (auch: Verknüpfung auf dem Weg) zählt nicht als
    /// `missing`, sondern als Fehler.
    static func entry(_ path: String) throws(Failure) -> Entry {
        var st = stat()
        guard fstatat(AT_FDCWD, path, &st, AT_SYMLINK_NOFOLLOW_ANY) == 0 else {
            if errno == ENOENT { return .missing }
            throw .last
        }
        switch st.st_mode & S_IFMT {
        case S_IFLNK: return .link
        case S_IFDIR: return .directory
        case S_IFREG: return .file
        default: return .other
        }
    }

    /// Ziel einer Verknüpfung, gelesen über den Ordner darüber.
    static func readLink(_ path: String) throws(Failure) -> String {
        let (dir, name) = try openParent(path)
        defer { close(dir) }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let n = readlinkat(dir, name, &buffer, Int(PATH_MAX))
        guard n >= 0 else { throw .last }
        return String(decoding: buffer[0..<n].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// Umbenennen; `swap` tauscht zwei vorhandene Einträge, `exclusive` überschreibt nichts.
    static func rename(_ from: String, _ to: String, swap: Bool = false, exclusive: Bool = false) throws(Failure) {
        var flags = UInt32(RENAME_NOFOLLOW_ANY)
        if swap { flags |= UInt32(RENAME_SWAP) }
        if exclusive { flags |= UInt32(RENAME_EXCL) }
        guard renamex_np(from, to, flags) == 0 else { throw .last }
    }

    /// Datei oder Verknüpfung löschen (kein Ordner).
    static func unlink(_ path: String) throws(Failure) {
        guard unlinkat(AT_FDCWD, path, AT_SYMLINK_NOFOLLOW_ANY) == 0 else { throw .last }
    }

    /// Neuer Ordner mit genau `mode`.
    static func makeDirectory(_ path: String, mode: mode_t = 0o700) throws(Failure) {
        let (dir, name) = try openParent(path)
        defer { close(dir) }
        try makeDirectory(at: dir, name, mode: mode)
    }

    /// Verknüpfung `path` → `destination` anlegen.
    static func symlink(_ destination: String, at path: String) throws(Failure) {
        let (dir, name) = try openParent(path)
        defer { close(dir) }
        guard symlinkat(destination, dir, name) == 0 else { throw .last }
    }

    /// Einträge eines Ordners (ohne „.“ und „..“), gelesen über einen Deskriptor.
    static func list(_ path: String) throws(Failure) -> [String] {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw .last }
        defer { close(fd) }
        return try names(in: fd)
    }

    /// Löscht `path` samt Inhalt, ohne irgendwo einer Verknüpfung zu folgen: eine Verknüpfung fällt selbst weg, ein Ordner wird
    /// über Deskriptoren geleert (Unterordner nur mit `O_NOFOLLOW` geöffnet). Fehlt etwas, ist das kein Fehler.
    static func removeTree(_ path: String) throws(Failure) {
        switch try entry(path) {
        case .missing: return
        case .directory:
            let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard fd >= 0 else { throw .last }
            defer { close(fd) }
            try empty(fd, depth: 0)
            guard unlinkat(AT_FDCWD, path, AT_REMOVEDIR | AT_SYMLINK_NOFOLLOW_ANY) == 0 else { throw .last }
        default:
            try unlink(path)
        }
    }

    /// Legt `path` neu an (darf es nicht geben) und schreibt die Dateien hinein, alles relativ zu Deskriptoren.
    static func writeNewFolder(_ path: String, files: [SnapshotFile]) throws(Failure) {
        let (parent, name) = try openParent(path)
        defer { close(parent) }
        try makeDirectory(at: parent, name, mode: 0o700)
        let root = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard root >= 0 else { throw .last }
        defer { close(root) }
        for f in files {
            let parts = f.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard !parts.isEmpty, parts.allSatisfy(validName) else { throw Failure(code: EINVAL) }
            var dir = dup(root)
            guard dir >= 0 else { throw .last }
            defer { close(dir) }
            for p in parts.dropLast() {
                var st = stat()
                if fstatat(dir, p, &st, AT_SYMLINK_NOFOLLOW) != 0 {
                    guard errno == ENOENT else { throw .last }
                    try makeDirectory(at: dir, p, mode: 0o700)
                }
                let next = openat(dir, p, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else { throw .last }
                close(dir)
                dir = next
            }
            try writeFile(at: dir, parts[parts.count - 1], f.data, mode: f.executable ? 0o700 : 0o600)
        }
    }

    // MARK: Intern

    /// Höchste Ordnertiefe beim Löschen (Pakete und Tools haben höchstens wenige Ebenen).
    static let maxDepth = 64

    private static func validName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    /// Öffnet den Ordner über `path` (ohne Verknüpfung auf dem Weg) und liefert den letzten Namen.
    private static func openParent(_ path: String) throws(Failure) -> (Int32, String) {
        guard path.hasPrefix("/"), let slash = path.lastIndex(of: "/") else { throw Failure(code: EINVAL) }
        let name = String(path[path.index(after: slash)...])
        guard validName(name) else { throw Failure(code: EINVAL) }
        let parent = slash == path.startIndex ? "/" : String(path[..<slash])
        let fd = open(parent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw .last }
        return (fd, name)
    }

    private static func makeDirectory(at dir: Int32, _ name: String, mode: mode_t) throws(Failure) {
        guard mkdirat(dir, name, mode) == 0 else { throw .last }
        let fd = openat(dir, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw .last }
        defer { close(fd) }
        guard fchmod(fd, mode) == 0 else { throw .last } // umask
    }

    private static func writeFile(at dir: Int32, _ name: String, _ data: Data, mode: mode_t) throws(Failure) {
        let fd = openat(dir, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw .last }
        defer { close(fd) }
        guard fchmod(fd, mode) == 0 else { throw .last }
        var offset = 0
        while offset < data.count {
            let n = data.withUnsafeBytes { write(fd, $0.baseAddress! + offset, data.count - offset) }
            guard n > 0 else {
                if n < 0, errno == EINTR { continue }
                throw .last
            }
            offset += n
        }
    }

    private static func names(in fd: Int32) throws(Failure) -> [String] {
        let copy = dup(fd)
        guard copy >= 0, let stream = fdopendir(copy) else {
            let failure = Failure.last
            if copy >= 0 { close(copy) }
            throw failure
        }
        defer { closedir(stream) }
        var out: [String] = []
        while let e = readdir(stream) {
            let name = withUnsafeBytes(of: e.pointee.d_name) { raw in
                String(decoding: raw.prefix(Int(e.pointee.d_namlen)), as: UTF8.self)
            }
            if name != "." && name != ".." { out.append(name) }
        }
        return out
    }

    private static func empty(_ fd: Int32, depth: Int) throws(Failure) {
        guard depth < maxDepth else { throw Failure(code: ELOOP) }
        for name in try names(in: fd) {
            var st = stat()
            guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
                if errno == ENOENT { continue }
                throw .last
            }
            if st.st_mode & S_IFMT == S_IFDIR {
                let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else { throw .last }
                do throws(Failure) {
                    try empty(child, depth: depth + 1)
                    close(child)
                } catch {
                    close(child)
                    throw error
                }
                guard unlinkat(fd, name, AT_REMOVEDIR) == 0 else { throw .last }
            } else {
                guard unlinkat(fd, name, 0) == 0 else { throw .last }
            }
        }
    }
}
