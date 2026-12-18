import Foundation
import os

/// Arbeitsordner für Lotse und die Shell (Freiheit-Design B1): Screenshots liegen hier, die Shell darf hier alles. Standard
/// `~/Library/Caches/dev.hauss.lotse/scratch/` (`LotsePaths.scratchDirectory`), 0700; der Prüfstand nimmt einen Ordner im
/// Lauf, Tests einen im Temp-Ordner. Aufräumen und Leeren gehen über `SafeFS.removeTree`, das keiner Verknüpfung folgt: die
/// Shell kann hier Verknüpfungen nach draußen anlegen.
public struct Scratchpad: Sendable {
    /// Älteres fliegt beim Aufräumen raus.
    public static let maxAge: TimeInterval = 7 * 86_400
    /// Darüber fliegen die ältesten Einträge raus.
    public static let maxBytes: Int64 = 1 << 30

    public let root: URL
    private static let log = Logger(subsystem: "dev.hauss.lotse", category: "scratch")

    public init(root: URL) { self.root = root }

    public static var standard: Scratchpad { Scratchpad(root: LotsePaths.scratchDirectory) }

    /// Der Ordner ohne Verknüpfungen auf dem Weg (`/var` → `/private/var`); so sieht ihn auch Seatbelt.
    public var path: String {
        guard let real = realpath(root.path, nil) else { return root.standardizedFileURL.path }
        defer { free(real) }
        return String(cString: real)
    }

    /// Legt den Ordner an (0700) bzw. schränkt einen vorhandenen auf 0700 ein. Eine Verknüpfung an seiner Stelle gilt nicht.
    public func prepare() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var st = stat()
        guard lstat(root.path, &st) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard st.st_mode & S_IFMT == S_IFDIR else { throw POSIXError(.ENOTDIR) }
        if st.st_mode & 0o077 != 0, chmod(root.path, 0o700) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Einträge der obersten Ebene, älter als `maxAge` (Änderungszeit, nicht verfolgt), dann die ältesten, bis alles unter
    /// `maxBytes` liegt. Fehler einzelner Einträge werden protokolliert, der Rest läuft weiter.
    public func prune(now: Date = Date(), maxAge: TimeInterval = Scratchpad.maxAge, maxBytes: Int64 = Scratchpad.maxBytes) {
        let base = path
        var entries: [(name: String, time: Date, bytes: Int64)] = []
        for name in (try? FileManager.default.contentsOfDirectory(atPath: base)) ?? [] {
            var st = stat()
            guard lstat(base + "/" + name, &st) == 0 else { continue }
            let time = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
            entries.append((name, time, Self.size(base + "/" + name)))
        }
        entries.sort { $0.time < $1.time }
        var total = entries.reduce(0) { $0 + $1.bytes }
        for e in entries {
            guard now.timeIntervalSince(e.time) > maxAge || total > maxBytes else { continue }
            if remove(base + "/" + e.name) { total -= e.bytes }
        }
    }

    /// Leert den Ordner („Verlauf löschen“); der Ordner selbst bleibt.
    public func clear() {
        let base = path
        for name in (try? FileManager.default.contentsOfDirectory(atPath: base)) ?? [] { _ = remove(base + "/" + name) }
    }

    /// Neue Datei `<prefix>-JJJJMMTT-HHMMSS[-n].<ext>` (0600, `O_EXCL|O_NOFOLLOW`: nie überschrieben, nie über eine
    /// Verknüpfung); liefert den Pfad.
    public func write(_ data: Data, prefix: String, ext: String, date: Date = Date(), timeZone: TimeZone = .current) throws -> String {
        try prepare()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyyMMdd-HHmmss"
        let stem = "\(prefix)-\(f.string(from: date))"
        let base = path
        for n in 1...100 {
            let file = base + "/" + stem + (n == 1 ? "" : "-\(n)") + "." + ext
            let fd = open(file, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            if fd < 0 {
                if errno == EEXIST { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            try handle.close()
            return file
        }
        throw POSIXError(.EEXIST)
    }

    private func remove(_ path: String) -> Bool {
        do throws(SafeFS.Failure) {
            try SafeFS.removeTree(path)
            return true
        } catch {
            Self.log.error("Scratchpad: \(path, privacy: .private) nicht gelöscht: \(error.text, privacy: .public)")
            return false
        }
    }

    /// Bytes unter `path`, ohne Verknüpfungen zu folgen.
    static func size(_ path: String) -> Int64 {
        var st = stat()
        guard lstat(path, &st) == 0 else { return 0 }
        guard st.st_mode & S_IFMT == S_IFDIR else { return Int64(st.st_size) }
        return ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).reduce(0) { $0 + size(path + "/" + $1) }
    }
}
