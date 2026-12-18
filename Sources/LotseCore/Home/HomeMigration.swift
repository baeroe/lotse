import Foundation
import os

/// Einmaliger Umzug von `~/.config/lotse` nach `LotseHome` (Toolkit-Design, „Verzeichnis ~/.lotse“), beim Start vor dem Laden.
///
/// Ablauf: Marke `.migrating` im Ziel, je Datei eine Zwischendatei (0600) schreiben, zurücklesen und vergleichen, dann per
/// `rename` an ihren Platz; `customInstructions` aus settings.json wird `instructions.md`. Erst wenn alles steht: `MOVED.txt` am
/// alten Ort, alte Dateien unverändert in `backup-<JJJJ-MM-TT>/` daneben verschieben (nie löschen: es kann die einzige Kopie
/// sein; lässt sich eine nicht verschieben, bleibt sie liegen), Marke weg. Scheitert vorher etwas, fliegt alles Neue wieder
/// raus und der alte Ort bleibt unberührt. Stürzt Lotse dazwischen ab, findet der nächste Start die Marke und macht weiter.
/// Gibt es `MOVED.txt`, wird der alte Ort nie wieder gelesen.
public enum HomeMigration {
    public enum Result: Equatable, Sendable {
        /// Nichts umzuziehen (frischer Start oder schon umgezogen).
        case nothing
        /// Umgezogen; die Dateinamen am neuen Ort.
        case moved([String])
        /// Nach einem Abbruch fertig umgezogen.
        case resumed([String])
        /// Am neuen Ort gibt es schon diese Dateien: nichts angefasst.
        case bothExist([String])
        /// Gescheitert, nichts verschoben; Grund.
        case failed(String)
    }

    /// Diese Dateien ziehen um (Skills unter `~/.agents/skills` nicht, Entscheidung 5).
    public static let files = ["settings.json", "mcp.json", "memory.md"]
    public static let markerName = ".migrating"
    public static let movedName = "MOVED.txt"
    /// Ordner am alten Ort, in den die alten Dateien nach dem Umzug wandern: `backup-<JJJJ-MM-TT>` (gibt es dort schon eine
    /// gleichnamige Datei, `backup-<JJJJ-MM-TT>-2` usw.).
    public static let backupPrefix = "backup-"
    private static let log = Logger(subsystem: "dev.hauss.lotse", category: "migration")

    /// Was `run` jetzt täte, ohne etwas anzufassen (nur Dateiprüfungen): einen abgebrochenen Umzug fertig machen
    /// (`resume`), umziehen (`move`), nichts (`nothing`) oder wegen Dateien am neuen Ort nichts (`bothExist`).
    enum Decision: Equatable { case nothing, bothExist([String]), move, resume }

    static func decide(home: LotseHome, legacy: URL) -> Decision {
        if FileManager.default.fileExists(atPath: home.root.appendingPathComponent(markerName).path) { return .resume }
        let present = files.filter { exists(legacy.appendingPathComponent($0)) }
        guard !present.isEmpty, !exists(legacy.appendingPathComponent(movedName)) else { return .nothing }
        let targets = (files + [InstructionsSource.fileName]).filter { exists(home.root.appendingPathComponent($0)) }
        return targets.isEmpty ? .move : .bothExist(targets)
    }

    /// Steht ein Umzug aus, den der nächste Start machen würde? Genau die Entscheidung von `run`: „beides da“ steht nicht aus
    /// (dabei bleibt es bei jedem Start).
    public static func isPending(home: LotseHome, legacy: URL) -> Bool {
        switch decide(home: home, legacy: legacy) {
        case .move, .resume: true
        case .nothing, .bothExist: false
        }
    }

    public static func run(home: LotseHome, legacy: URL, now: Date = Date()) -> Result {
        let fm = FileManager.default
        let marker = home.root.appendingPathComponent(markerName)
        let resuming: Bool
        switch decide(home: home, legacy: legacy) {
        case .nothing: return .nothing
        case .bothExist(let targets):
            log.error("Umzug übersprungen: am neuen Ort gibt es schon \(targets.joined(separator: ", "), privacy: .public)")
            return .bothExist(targets)
        case .move: resuming = false
        case .resume: resuming = true
        }
        let present = files.filter { exists(legacy.appendingPathComponent($0)) }
        var written: [String] = []
        do {
            if !fm.fileExists(atPath: home.root.path) {
                try fm.createDirectory(at: home.root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            // Hier liegen gleich Einstellungen mit möglichen Geheimnissen (mcp.json): nur für den Nutzer.
            chmod(home.root.path, 0o700)
            if resuming { removeLeftovers(in: home) } else { try Snapshot.replaceFile(marker, with: Data(legacy.path.utf8)) }
            for name in present {
                let data = try Snapshot.read(legacy.appendingPathComponent(name).path, limit: 16 * 1024 * 1024).0
                if name == "settings.json" {
                    let (settings, instructions) = split(settings: data)
                    if let instructions {
                        try place(Data(instructions.utf8), as: InstructionsSource.fileName, in: home)
                        written.append(InstructionsSource.fileName)
                    }
                    try place(settings, as: name, in: home)
                } else {
                    try place(data, as: name, in: home)
                }
                written.append(name)
            }
        } catch {
            // Nur bei einem frischen Umzug sicher zurückzunehmen: dann gab es keine der Dateien am neuen Ort.
            if !resuming {
                for name in written { unlink(home.root.appendingPathComponent(name).path) }
                unlink(marker.path)
            }
            let reason = (error as? SnapshotProblem)?.message ?? error.localizedDescription
            log.error("Umzug gescheitert: \(reason, privacy: .public)")
            return .failed(reason)
        }
        // Ab hier steht alles am neuen Ort; der alte wird nur noch aufgeräumt. Die alten Dateien wandern in eine Sicherung.
        let left = files.filter { exists(legacy.appendingPathComponent($0)) }
        let backup = left.isEmpty ? nil : makeBackupDirectory(in: legacy, for: left, now: now)
        if !left.isEmpty, backup == nil { log.error("Sicherung nicht angelegt; alte Dateien bleiben liegen") }
        // Aufgelöster Pfad, dann ohne jede Verknüpfung auf dem Weg: wer den Sicherungsordner nach dem Anlegen gegen eine
        // Verknüpfung tauscht, lenkt die Dateien nicht anderswohin (dann bleiben sie liegen).
        let moved = left.filter { name in
            let ok = backup.map {
                renamex_np($0.deletingLastPathComponent().appendingPathComponent(name).path, $0.appendingPathComponent(name).path,
                           UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0
            } ?? false
            if !ok { log.error("Alte Datei \(name, privacy: .public) nicht in die Sicherung verschoben; sie bleibt liegen") }
            return ok
        }
        // Erst jetzt: MOVED.txt nennt nur, was wirklich in der Sicherung liegt.
        do {
            try Snapshot.replaceFile(legacy.appendingPathComponent(movedName),
                                     with: Data(ApprovalTexts.movedFile(home.root.path, backup: backup?.lastPathComponent,
                                                                        moved: moved).utf8), mode: 0o644)
        } catch {
            log.error("MOVED.txt nicht geschrieben: \(error.localizedDescription, privacy: .public)")
        }
        unlink(marker.path)
        let names = (files + [InstructionsSource.fileName]).filter { exists(home.root.appendingPathComponent($0)) }
        log.info("Umgezogen nach \(home.root.path, privacy: .public): \(names.joined(separator: ", "), privacy: .public)")
        return resuming ? .resumed(names) : .moved(names)
    }

    /// Legt `backup-<JJJJ-MM-TT>` (Ortszeit) am alten Ort an (0700, `mkdir` legt nie über eine Verknüpfung an); gibt es ihn schon
    /// als echten Ordner ohne eine der `names`, wird er genommen, sonst der nächste mit `-2`, `-3` … Eine Verknüpfung an der Stelle
    /// wird nie genommen. Liefert den aufgelösten Pfad; nil, wenn nichts ging.
    static func makeBackupDirectory(in legacy: URL, for names: [String], now: Date) -> URL? {
        guard let root = SkillCatalog.canonical(legacy.path) else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let base = backupPrefix + f.string(from: now)
        for n in 1...100 {
            let dir = URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent(n == 1 ? base : "\(base)-\(n)", isDirectory: true)
            if mkdir(dir.path, 0o700) == 0 { return dir }
            guard errno == EEXIST else { return nil }
            var st = stat()
            if lstat(dir.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR,
               !names.contains(where: { exists(dir.appendingPathComponent($0)) }) { return dir }
        }
        return nil
    }

    /// settings.json ohne `customInstructions` (Schlüssel und Format sonst unverändert) und die Anweisungen, wenn welche
    /// darin standen. Ist die Datei kein JSON-Objekt, bleibt sie, wie sie ist.
    static func split(settings data: Data) -> (Data, String?) {
        guard case .object(var o)? = try? JSONValue.parse(data) else { return (data, nil) }
        guard let value = o.removeValue(forKey: "customInstructions") else { return (data, nil) }
        let encoded = (try? JSONValue.object(o).encoded(pretty: true)) ?? data
        guard let text = value.stringValue, !text.isEmpty else { return (encoded, nil) }
        return (encoded, text)
    }

    /// Zwischendatei (0600) schreiben, zurücklesen und vergleichen, dann an ihren Platz.
    static func place(_ data: Data, as name: String, in home: LotseHome) throws {
        let target = home.root.appendingPathComponent(name)
        let tmp = home.root.appendingPathComponent(".\(name).migrating-\(UUID().uuidString)")
        do {
            try Snapshot.writeFile(data, to: tmp, mode: 0o600)
            let (back, _) = try Snapshot.read(tmp.path, limit: data.count + 1)
            guard back == data else { throw SnapshotProblem(L("%@: Kopie weicht ab", name)) }
            guard rename(tmp.path, target.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            unlink(tmp.path)
            throw error
        }
    }

    /// Zwischendateien eines abgebrochenen Umzugs.
    static func removeLeftovers(in home: LotseHome) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: home.root.path)) ?? []
        where name.hasPrefix(".") && name.contains(".migrating-") {
            unlink(home.root.appendingPathComponent(name).path)
        }
    }

    /// Gibt es den Pfad (auch als Verknüpfung ins Leere)?
    static func exists(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0
    }
}
