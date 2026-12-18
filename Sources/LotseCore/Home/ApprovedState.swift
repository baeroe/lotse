import Foundation
import os

/// Zustand eines Eintrags gegenüber dem bestätigten Stand.
public enum ApprovalStatus: Equatable, Sendable {
    /// Bestätigt und unverändert.
    case approved
    /// Neu, wartet auf Bestätigung.
    case new
    /// Geändert, wartet auf Bestätigung.
    case changed
    /// Bestätigt, aber nicht mehr auf der Platte (wird beim nächsten `prune` entfernt: Löschen wirkt sofort).
    case deleted
    /// Nicht lesbar oder zu groß, kann nicht bestätigt werden; bestätigter Inhalt gilt wie bei einer wartenden Änderung.
    case invalid(String)

    public var isWaiting: Bool { self == .new || self == .changed }
}

public struct ApprovalEntry: Equatable, Sendable, Identifiable {
    public var id: String { "\(kind.rawValue)/\(key)" }
    public let kind: ApprovalKind
    public let key: String
    public let status: ApprovalStatus
}

/// Eine wartende Änderung mit altem (bestätigte Kopie) und neuem Inhalt (Platte).
public struct PendingChange: Equatable, Sendable, Identifiable {
    public var id: String { "\(kind.rawValue)/\(key)" }
    public let kind: ApprovalKind
    public let key: String
    /// Hash der bestätigten Fassung beim Erstellen; nil bei einem neuen Eintrag. Übernehmen/Verwerfen gelten nur, solange er gleich ist.
    public let approvedHash: String?
    /// Bestätigte Kopie; nil bei einem neuen Eintrag oder wenn sie fehlt bzw. nicht zum Hash passt (`copyMissing`).
    public let old: Snapshot?
    public let new: Snapshot
    /// Inhalt führt Code aus (Server-Befehl, ausführbare Datei): kein „Alle übernehmen“.
    public let runsCode: Bool
    /// Nur Schalter geändert und dabei etwas eingeschaltet (MCP-Server oder -Werkzeug).
    public let turnsOn: Bool

    public init(kind: ApprovalKind, key: String, approvedHash: String?, old: Snapshot?, new: Snapshot, runsCode: Bool, turnsOn: Bool = false) {
        self.kind = kind; self.key = key; self.approvedHash = approvedHash; self.old = old; self.new = new
        self.runsCode = runsCode; self.turnsOn = turnsOn
    }

    public var isNew: Bool { approvedHash == nil }
    /// Bestätigt, aber die Kopie fehlt: kein Verwerfen (es gäbe nichts, worauf zurückgesetzt würde), nur Übernehmen oder warten.
    public var copyMissing: Bool { !isNew && old == nil }
    /// Vollständiger Diff für das Bestätigungsfenster.
    public var diff: String { ChangeDiff.text(old: old, new: new) }
}

/// Bestätigter Stand (Toolkit-Design, „Bestätigter Stand“ und Entscheidung 3): je Eintrag Art, Schlüssel und SHA-256 des
/// bestätigten Inhalts in `state/approved.json`, dazu eine Kopie unter `state/approved/<art>/<schlüssel>/`. Neues und
/// Geändertes wird erst nach Bestätigung wirksam; bis dahin gilt bei Anweisungen und MCP-Servern die Kopie, Skills und Tools
/// sind inaktiv. Löschen wirkt sofort und entfernt den Eintrag.
///
/// Eine neue Art braucht nur einen Fall in `ApprovalKind` und eine `ApprovalSource` in `standard`.
public final class ApprovedState: Sendable {
    public enum LoadResult: Equatable, Sendable {
        /// approved.json gelesen.
        case loaded
        /// Erster Start (`approveExisting`): alles Vorhandene gilt als bestätigt; Anzahl der Einträge.
        case firstStart(Int)
        /// approved.json fehlt oder ist kaputt (auch ohne `state/`): nichts gilt als bestätigt.
        case unreadable
    }

    struct RecordKey: Hashable, Sendable { let kind: String; let key: String }
    private struct Record: Codable { var kind: String; var key: String; var hash: String }
    private struct FileFormat: Codable { var version = 1; var entries: [Record] }

    public let home: LotseHome
    private let sources: [any ApprovalSource]
    /// Bestätigte Hashes; Arten, die diese Version nicht kennt, bleiben beim Schreiben erhalten.
    private let hashes = OSAllocatedUnfairLock<[RecordKey: String]>(initialState: [:])
    /// Reiht Schreibvorgänge (Kopie, approved.json) hintereinander.
    private let writeLock = NSLock()
    private static let log = Logger(subsystem: "dev.hauss.lotse", category: "approved")

    public init(home: LotseHome, sources: [any ApprovalSource]) {
        self.home = home
        self.sources = sources
    }

    /// Anweisungen, MCP-Server, Skills, Tools und eigene Wörter unter `home`.
    public static func standard(_ home: LotseHome) -> ApprovedState {
        ApprovedState(home: home, sources: [
            InstructionsSource(file: home.instructionsFile),
            WordsSource(file: home.wordsFile),
            MCPServerSource(file: home.mcpFile),
            FolderSource(kind: .skill, root: home.skillsDirectory),
            FolderSource(kind: .tool, root: home.toolsDirectory),
        ])
    }

    public func source(_ kind: ApprovalKind) -> (any ApprovalSource)? { sources.first { $0.kind == kind } }

    // MARK: Laden

    /// Beim Start. `approveExisting` nur, wenn dieser Start umgezogen ist oder es `LotseHome.root` vor diesem Start nicht gab
    /// (entscheidet `AppController.prepareHome`): dann gilt alles Vorhandene als bestätigt (es war es schon bzw. es gibt nichts). Sonst gilt bei
    /// fehlendem oder kaputtem approved.json (auch ohne `state/`) nichts als bestätigt: wer `state/` löscht, schaltet so nichts frei.
    /// `except`: Arten, die auch beim ersten Start nicht als bestätigt gelten (`HomeSetup`: Tools, ausführbarer Code).
    @discardableResult
    public func load(approveExisting: Bool, except excluded: Set<ApprovalKind> = []) -> LoadResult {
        if approveExisting {
            hashes.withLock { $0 = [:] }
            var count = 0
            for e in entries() where e.status.isWaiting && !excluded.contains(e.kind) {
                if (try? approveCurrent(e.kind, e.key)) != nil { count += 1 }
            }
            do { try writeFile() } catch { Self.log.error("approved.json nicht angelegt: \(error.localizedDescription, privacy: .public)") }
            return .firstStart(count)
        }
        guard let data = try? Data(contentsOf: home.approvedFile),
              let file = try? JSONDecoder().decode(FileFormat.self, from: data) else {
            hashes.withLock { $0 = [:] }
            Self.log.error("approved.json fehlt oder ist kaputt: nichts gilt als bestätigt")
            return .unreadable
        }
        hashes.withLock { h in
            h = [:]
            for r in file.entries { h[RecordKey(kind: r.kind, key: r.key)] = r.hash }
        }
        return .loaded
    }

    // MARK: Abfragen

    /// Hash des bestätigten Inhalts, nil wenn nicht bestätigt.
    public func approvedHash(_ kind: ApprovalKind, _ key: String) -> String? {
        hashes.withLock { $0[RecordKey(kind: kind.rawValue, key: key)] }
    }

    /// Die bestätigte Kopie, nur wenn sie zum Hash passt (sonst nil: lieber nichts als Unbestätigtes).
    public func approvedSnapshot(_ kind: ApprovalKind, _ key: String) -> Snapshot? {
        guard let hash = approvedHash(kind, key) else { return nil }
        guard let copy = try? Snapshot.folder(copyDirectory(kind, key)), copy.hash == hash else {
            Self.log.error("Kopie von \(kind.rawValue, privacy: .public)/\(key, privacy: .public) fehlt oder passt nicht zum Hash")
            return nil
        }
        return copy
    }

    public func status(_ kind: ApprovalKind, _ key: String) -> ApprovalStatus {
        guard let source = source(kind) else { return .deleted }
        return status(source, key)
    }

    private func status(_ source: any ApprovalSource, _ key: String) -> ApprovalStatus {
        let hash = approvedHash(source.kind, key)
        switch source.snapshot(key) {
        case nil: return .deleted // nie bestätigt und nicht da: zählt wie gelöscht (nichts wirksam, nichts wartet)
        case .failure(let p): return .invalid(p.message)
        case .success(let s):
            guard let hash else { return .new }
            return s.hash == hash || switchChange(source, key, s) == .offOnly ? .approved : .changed
        }
    }

    /// Nur Schalter geändert (bei Quellen mit Schaltern)? Liest dazu die bestätigte Kopie.
    private func switchChange(_ source: any ApprovalSource, _ key: String, _ new: Snapshot) -> SwitchChange? {
        guard source.hasSwitches, let old = approvedSnapshot(source.kind, key) else { return nil }
        return source.switchChange(from: old, to: new)
    }

    /// Alles auf der Platte und alles Bestätigte, je Art in Schlüssel-Reihenfolge. Quellen, die gerade nicht lesbar sind,
    /// fehlen (ihr Stand bleibt).
    public func entries() -> [ApprovalEntry] {
        var out: [ApprovalEntry] = []
        for source in sources {
            guard let keys = source.keys() else { continue }
            for key in keys { out.append(ApprovalEntry(kind: source.kind, key: key, status: status(source, key))) }
            let gone = hashes.withLock { h in h.keys.filter { $0.kind == source.kind.rawValue && !keys.contains($0.key) }.map(\.key) }
            for key in gone.sorted() { out.append(ApprovalEntry(kind: source.kind, key: key, status: .deleted)) }
        }
        return out
    }

    /// Wartende Änderungen (neu oder geändert) mit Diff, nach Art und Schlüssel.
    public func pending() -> [PendingChange] {
        var out: [PendingChange] = []
        for source in sources {
            guard let keys = source.keys() else { continue }
            for key in keys {
                guard case .success(let new)? = source.snapshot(key) else { continue }
                let hash = approvedHash(source.kind, key)
                guard new.hash != hash else { continue }
                let old = hash == nil ? nil : approvedSnapshot(source.kind, key)
                let switches = old.flatMap { source.hasSwitches ? source.switchChange(from: $0, to: new) : nil }
                guard switches != .offOnly else { continue } // nur abgeschaltet: gilt sofort, `settle` bestätigt es
                out.append(PendingChange(kind: source.kind, key: key, approvedHash: hash, old: old, new: new,
                                         runsCode: source.runsCode(new), turnsOn: switches == .turnsOn))
            }
        }
        return out
    }

    /// Wirksamer Inhalt: bestätigt und unverändert (oder nur abgeschaltet) → der Inhalt auf der Platte; wartet eine Änderung
    /// (oder ist er ungültig) → bei Anweisungen und MCP-Servern die bestätigte Kopie, bei Skills und Tools nichts; gelöscht oder nie
    /// bestätigt → nichts. MCP-Server: `MCPConfigFile.effective` legt dazu noch die abgeschalteten Schalter der Platte darüber.
    public func effective(_ kind: ApprovalKind, _ key: String) -> Snapshot? {
        guard let source = source(kind), let hash = approvedHash(kind, key) else { return nil }
        switch source.snapshot(key) {
        case nil: return nil
        case .success(let s) where s.hash == hash || switchChange(source, key, s) == .offOnly: return s
        default: return kind.keepsApprovedWhilePending ? approvedSnapshot(kind, key) : nil
        }
    }

    /// Bestätigt, und der Ordner an genau diesem (aufgelösten) Ort hat den bestätigten Inhalt. Für Skript-Tools: geprüft wird
    /// der Ordner, aus dem gleich gestartet wird, nicht ein Pfad, der danach anders aufgelöst werden könnte. Hasht den Ordner.
    public func matches(_ kind: ApprovalKind, _ key: String, folder: URL) -> Bool {
        guard let hash = approvedHash(kind, key), let snapshot = try? Snapshot.folder(folder) else { return false }
        return snapshot.hash == hash
    }

    /// Bestätigt und unverändert (für Skills und Tools: nur dann aktiv). Liest und hasht den Inhalt jedes Mal neu.
    public func isEffective(_ kind: ApprovalKind, _ key: String) -> Bool { status(kind, key) == .approved }

    /// Eigene Anweisungen, wie sie in den Prompt gehen.
    public var instructions: String { InstructionsSource.text(effective(.instructions, InstructionsSource.key)) }

    /// Eigene Wörter, wie sie für die Spracherkennung gelten (ohne bestätigte Fassung: leer). Liest und hasht die Datei.
    public var wordList: WordList { WordList(data: effective(.words, WordsSource.key)?.file(WordsSource.fileName)?.data) }

    /// Darf ein Schreibvorgang aus Lotse selbst (Reiter, „Ja, immer“) gleich als bestätigt gelten? Nur wenn der Eintrag
    /// bestätigt und unverändert ist oder es ihn gar nicht gibt; wartet dort eine Änderung von außen, bleibt sie wartend.
    public func isTrusted(_ kind: ApprovalKind, _ key: String) -> Bool {
        switch status(kind, key) {
        case .approved, .deleted: true
        case .new, .changed, .invalid: false
        }
    }

    // MARK: Ändern

    /// „Übernehmen“: nur wenn auf der Platte noch genau `change.new` steht und die bestätigte Fassung dieselbe ist wie beim
    /// Zeigen; false sonst (dann erscheint der neue Stand als eigene Änderung).
    @discardableResult
    public func approve(_ change: PendingChange) throws -> Bool {
        guard approvedHash(change.kind, change.key) == change.approvedHash, let source = source(change.kind),
              case .success(let now)? = source.snapshot(change.key), now.hash == change.new.hash else { return false }
        try store(change.kind, change.key, now)
        return true
    }

    /// Genau das bestätigen, was Lotse selbst geschrieben hat (Reiter, „Ja, immer“; nach `isTrusted`), nicht was danach auf
    /// der Platte steht: eine Änderung von außen direkt nach dem Schreiben bleibt wartend. nil: Eintrag entfernt.
    public func approveWritten(_ kind: ApprovalKind, _ key: String, _ snapshot: Snapshot?) throws {
        if let snapshot { try store(kind, key, snapshot) } else { try remove(kind, key) }
    }

    /// Den Inhalt auf der Platte bestätigen (erster Start).
    func approveCurrent(_ kind: ApprovalKind, _ key: String) throws {
        guard let source = source(kind) else { return }
        switch source.snapshot(key) {
        case nil: try remove(kind, key)
        case .failure(let p): throw p
        case .success(let s): try store(kind, key, s)
        }
    }

    /// „Verwerfen“: Platte zurück auf die bestätigte Kopie; bei einem neuen Eintrag wird er gelöscht (das Fenster fragt vorher).
    /// Fehlt die Kopie eines bestätigten Eintrags, wird nichts gelöscht, sondern ein Fehler gemeldet.
    @discardableResult
    public func discard(_ change: PendingChange) throws -> Bool {
        guard approvedHash(change.kind, change.key) == change.approvedHash, let source = source(change.kind),
              case .success(let now)? = source.snapshot(change.key), now.hash == change.new.hash else { return false }
        if change.isNew {
            try source.restore(change.key, to: nil)
        } else {
            guard let old = approvedSnapshot(change.kind, change.key) else { throw SnapshotProblem(ApprovalTexts.problemCopyMissing) }
            try source.restore(change.key, to: old)
        }
        return true
    }

    /// Nachziehen, was sofort gilt: bestätigte Einträge, die es nicht mehr gibt, entfernen (Löschen wirkt sofort), und nur
    /// Abgeschaltetes bestätigen (damit späteres Einschalten von außen wartet). Liest nur Schlüssel und Einträge mit Schaltern,
    /// hasht keine Ordner; trotzdem Dateizugriffe, also nicht auf dem Main Actor. true, wenn sich etwas geändert hat.
    @discardableResult
    public func settle() -> Bool {
        var changed = false
        for source in sources {
            guard let keys = source.keys() else { continue }
            let present = Set(keys)
            let gone = hashes.withLock { h in h.keys.filter { $0.kind == source.kind.rawValue && !present.contains($0.key) }.map(\.key) }
            for key in gone {
                do { try remove(source.kind, key); changed = true } catch {
                    Self.log.error("Bestätigung nicht entfernt: \(error.localizedDescription, privacy: .public)")
                }
            }
            guard source.hasSwitches else { continue }
            for key in keys {
                guard let hash = approvedHash(source.kind, key), case .success(let s)? = source.snapshot(key), s.hash != hash,
                      switchChange(source, key, s) == .offOnly else { continue }
                do { try store(source.kind, key, s); changed = true } catch {
                    Self.log.error("Abschalten nicht bestätigt: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        return changed
    }

    // MARK: Dateien

    /// `state/approved/<art>/<schlüssel>`; der Schlüssel ist kodiert (nur A-Z, a-z, 0-9, „-“, „_“ bleiben), also nie „.“, „..“ oder „/“.
    func copyDirectory(_ kind: ApprovalKind, _ key: String) -> URL {
        home.approvedCopies.appendingPathComponent(kind.rawValue, isDirectory: true)
            .appendingPathComponent(Self.encode(key), isDirectory: true)
    }

    static func encode(_ key: String) -> String {
        var out = ""
        for b in key.utf8 {
            switch b {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "-"), UInt8(ascii: "_"):
                out.append(Character(Unicode.Scalar(b)))
            default:
                out += String(format: "%%%02X", b)
            }
        }
        return out.isEmpty ? "%" : out
    }

    /// Kopie neu daneben schreiben, tauschen, dann approved.json. Scheitert approved.json, passt die Kopie nicht mehr zum
    /// alten Hash: dann gilt nichts (lieber nichts als Unbestätigtes).
    private func store(_ kind: ApprovalKind, _ key: String, _ snapshot: Snapshot) throws {
        writeLock.lock(); defer { writeLock.unlock() }
        let target = copyDirectory(kind, key)
        let parent = target.deletingLastPathComponent()
        try ensureDirectory(home.stateDirectory)
        try ensureDirectory(home.approvedCopies)
        try ensureDirectory(parent)
        let fresh = parent.appendingPathComponent(".new-\(UUID().uuidString)", isDirectory: true)
        let old = parent.appendingPathComponent(".old-\(UUID().uuidString)", isDirectory: true)
        do { try snapshot.write(into: fresh) } catch {
            try? FileManager.default.removeItem(at: fresh)
            throw error
        }
        let hadOld = rename(target.path, old.path) == 0
        guard rename(fresh.path, target.path) == 0 else {
            let code = errno
            if hadOld { _ = rename(old.path, target.path) }
            try? FileManager.default.removeItem(at: fresh)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        if hadOld { try? FileManager.default.removeItem(at: old) }
        let rk = RecordKey(kind: kind.rawValue, key: key)
        let previous = hashes.withLock { h in defer { h[rk] = snapshot.hash }; return h[rk] }
        do { try writeFileLocked() } catch {
            hashes.withLock { $0[rk] = previous }
            throw error
        }
    }

    private func remove(_ kind: ApprovalKind, _ key: String) throws {
        writeLock.lock(); defer { writeLock.unlock() }
        let rk = RecordKey(kind: kind.rawValue, key: key)
        let previous = hashes.withLock { h in h.removeValue(forKey: rk) }
        guard previous != nil else { return }
        do { try writeFileLocked() } catch {
            hashes.withLock { $0[rk] = previous }
            throw error
        }
        try? FileManager.default.removeItem(at: copyDirectory(kind, key))
    }

    private func writeFile() throws {
        writeLock.lock(); defer { writeLock.unlock() }
        try writeFileLocked()
    }

    private func writeFileLocked() throws {
        try ensureDirectory(home.stateDirectory)
        let records = hashes.withLock { h in h.map { Record(kind: $0.key.kind, key: $0.key.key, hash: $0.value) } }
            .sorted { ($0.kind, $0.key) < ($1.kind, $1.key) }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try Snapshot.replaceFile(home.approvedFile, with: enc.encode(FileFormat(entries: records)))
    }

    private func ensureDirectory(_ url: URL) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
}
