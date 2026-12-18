import Foundation
import os

/// Eine Nachricht im durchgehenden Verlauf: was der Nutzer gesagt hat oder die Schlussantwort eines Zugs.
public struct HistoryEntry: Codable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable { case user, assistant }
    public var role: Role
    public var text: String
    public var time: Date
    /// Der Zug hat Fremdinhalt gelesen (Screenshot, MCP, Markierung/URL der Kontextzeile, älterer Verlauf). Solange er im
    /// Kontextfenster liegt, fragt „Auto“ bei allem, was nach draußen geht (F33, Freiheit-Design A3).
    public var foreign: Bool
    /// Dateien, die Lotse in diesem Zug angelegt hat (Screenshots im Scratchpad, Freiheit-Design B1), an der Antwort; im
    /// Kontextfenster als Zeile „[Dateien: …]“ darunter (`ContextLine.files`). Fehlt in der Datei, wenn leer.
    public var files: [String]

    public init(role: Role, text: String, time: Date, foreign: Bool, files: [String] = []) {
        self.role = role
        self.text = text
        self.time = time
        self.foreign = foreign
        self.files = files
    }

    private enum CodingKeys: String, CodingKey { case role, text, time = "t", foreign, files }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        role = try c.decode(Role.self, forKey: .role)
        text = try c.decode(String.self, forKey: .text)
        time = try c.decode(Date.self, forKey: .time)
        foreign = try c.decode(Bool.self, forKey: .foreign)
        files = try c.decodeIfPresent([String].self, forKey: .files) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(role, forKey: .role)
        try c.encode(text, forKey: .text)
        try c.encode(time, forKey: .time)
        try c.encode(foreign, forKey: .foreign)
        if !files.isEmpty { try c.encode(files, forKey: .files) }
    }
}

/// Platz eines laufenden Zugs in der Schreibreihe des Verlaufs (`ConversationHistory.beginTurn`).
public struct TurnSlot: Hashable, Sendable {
    let id: Int
    let time: Date
}

/// Durchgehender Verlauf (Gedächtnis/Verlauf-Design, Abschnitt 4): Nutzer-Nachrichten und Schlussantworten, ohne
/// Tool-Aufrufe, Tool-Ergebnisse und Zwischentexte. Liegt als JSON-Zeilen in `fileURL` (0600, nur angehängt, Symlinks werden
/// nicht verfolgt); `nil` hält ihn nur im Speicher (Eval, Tests). Eingesetzte MCP-Geheimnisse werden wie im Trace geschwärzt.
///
/// Eine Schreibreihe: Ein Zug reserviert seinen Platz, wenn er beginnt (`beginTurn`), und füllt ihn an seinem Ende, auch wenn
/// das nach einem Abbruch erst später geschieht. Was in der Zwischenzeit kommt (Meldung einer Wache), wartet dahinter; in
/// Speicher und Datei landet alles in der Reihenfolge der Plätze.
public actor ConversationHistory {
    /// So viele Nachrichten vor dem aktuellen Zug stehen im Kontext (Nutzer und Lotse zusammen gezählt).
    public static let window = 20
    public static let maxAgeDays = 30

    public private(set) var entries: [HistoryEntry] = []
    private let fileURL: URL?
    private let now: @Sendable () -> Date
    private var redactions: [String] = []
    private enum Slot { case open(Int), ready([HistoryEntry]) }
    /// Noch nicht geschriebene Plätze, älteste zuerst; geschrieben wird der fertige Anfang.
    private var queue: [Slot] = []
    private var slotCounter = 0
    private let logger = Logger(subsystem: "dev.hauss.lotse", category: "history")

    public init(fileURL: URL?, now: @escaping @Sendable () -> Date = Date.init) {
        self.fileURL = fileURL
        self.now = now
    }

    /// Liest die Datei beim Start; kaputte Zeilen werden übergangen, Einträge älter als 30 Tage gelöscht (auch in der Datei).
    public func load() {
        guard let fileURL else { return }
        let fd = open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            if errno != ENOENT { logger.error("Verlauf nicht lesbar: \(String(cString: strerror(errno)), privacy: .public)") }
            return
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let data: Data
        do { data = try handle.readToEnd() ?? Data() } catch {
            logger.error("Verlauf nicht lesbar: \(error.localizedDescription, privacy: .public)")
            return
        }
        let decoder = Self.decoder()
        let lines = data.split(separator: 0x0A)
        let cutoff = now().addingTimeInterval(-Double(Self.maxAgeDays) * 86_400)
        entries = lines.compactMap { try? decoder.decode(HistoryEntry.self, from: Data($0)) }.filter { $0.time >= cutoff }
        guard entries.count != lines.count else { return }  // Altes oder Kaputtes fliegt auch aus der Datei
        do { try rewrite(fileURL) } catch {
            logger.error("Verlauf nicht gekürzt: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Werte, die nie im Verlauf stehen dürfen (die eingesetzten MCP-Geheimnisse), längste zuerst.
    public func setRedactions(_ values: [String]) { redactions = values.filter { !$0.isEmpty }.sorted { $0.count > $1.count } }

    /// Reserviert den Platz eines Zugs, der gerade beginnt; `recordTurn` füllt ihn.
    public func beginTurn() -> TurnSlot {
        slotCounter += 1
        queue.append(.open(slotCounter))
        return TurnSlot(id: slotCounter, time: now())
    }

    /// Hält einen Zug fest: was der Nutzer gesagt hat und die Schlussantwort. `foreign`: der Zug war markiert (selbst Fremdes
    /// gelesen oder im markierten Fenster); die Marke trägt die Antwort, denn nur sie kann Fremdes zitieren. Mit `slot` an dessen
    /// Platz (gibt es ihn nicht mehr, weil der Verlauf inzwischen gelöscht wurde, fällt der Zug weg), sonst am Ende.
    /// `files`: Dateien, die Lotse im Zug angelegt hat (an der Antwort).
    public func recordTurn(_ slot: TurnSlot? = nil, user: String, answer: String, foreign: Bool, files: [String] = []) {
        let time = now()
        let new = [
            HistoryEntry(role: .user, text: redacted(user), time: slot?.time ?? time, foreign: false),
            HistoryEntry(role: .assistant, text: redacted(answer), time: time, foreign: foreign, files: files),
        ]
        if let slot {
            guard let i = queue.firstIndex(where: { if case .open(slot.id) = $0 { true } else { false } }) else { return }
            queue[i] = .ready(new)
        } else {
            queue.append(.ready(new))
        }
        commit()
    }

    /// Meldung einer Wache als eigene Nachricht von Lotse (ohne Nutzer-Nachricht davor), damit der nächste Zug darauf aufbauen
    /// kann („ja, leg das Ticket an“). `foreign`: der Treffer stammt aus Fremdinhalt. Läuft noch ein Zug, kommt sie nach ihm.
    public func recordNotice(_ text: String, foreign: Bool) {
        queue.append(.ready([HistoryEntry(role: .assistant, text: redacted(text), time: now(), foreign: foreign)]))
        commit()
    }

    /// Schreibt den fertigen Anfang der Reihe: in den Speicher und mit einem `write` in die Datei. Zeiten steigen nie ab (eine
    /// Meldung, die hinter einem Zug gewartet hat, bekommt dessen Zeit).
    private func commit() {
        var batch: [HistoryEntry] = []
        while case .ready(let ready)? = queue.first {
            queue.removeFirst()
            for var e in ready {
                if let last = batch.last ?? entries.last, e.time < last.time { e.time = last.time }
                batch.append(e)
            }
        }
        guard !batch.isEmpty else { return }
        entries += batch
        guard let fileURL else { return }
        do { try append(batch, to: fileURL) } catch {
            logger.error("Verlauf nicht geschrieben: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Die letzten `count` Nachrichten, älteste zuerst.
    public func recent(_ count: Int = ConversationHistory.window) -> [HistoryEntry] { Array(entries.suffix(count)) }

    /// Bis zu `count` Nachrichten vor den letzten `before`, älteste zuerst; `total` = alle Nachrichten.
    public func page(before: Int, count: Int) -> (entries: [HistoryEntry], total: Int) {
        let end = max(0, entries.count - max(0, before))
        let start = max(0, end - max(0, count))
        return (Array(entries[start..<end]), entries.count)
    }

    /// „Verlauf löschen“: Speicher und Datei.
    public func clear() {
        entries = []
        queue = []
        guard let fileURL else { return }
        if unlink(fileURL.path) != 0, errno != ENOENT {
            logger.error("Verlauf nicht gelöscht: \(String(cString: strerror(errno)), privacy: .public)")
        }
    }

    private func redacted(_ s: String) -> String { SecretMask.redact(s, values: redactions) }

    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    private static func lines(_ entries: [HistoryEntry]) throws -> Data {
        let e = encoder()
        var data = Data()
        for entry in entries {
            data.append(try e.encode(entry))
            data.append(0x0A)
        }
        return data
    }

    /// Legt den Ordner mit 0700 an; gibt es ihn schon mit weiteren Rechten, wird er eingeschränkt.
    private static func createDirectory(for url: URL) throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var st = stat()
        guard lstat(folder.path, &st) == 0 else { throw posixError() }
        if st.st_mode & 0o077 != 0, (st.st_mode & S_IFMT) == S_IFDIR, chmod(folder.path, 0o700) != 0 { throw posixError() }
    }

    private static func posixError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    /// Ein `write` mit O_APPEND je Zug: Zeilen zweier Schreiber vermischen sich nicht.
    private func append(_ new: [HistoryEntry], to url: URL) throws {
        try Self.createDirectory(for: url)
        let fd = open(url.path, O_RDWR | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Self.posixError() }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard fchmod(fd, 0o600) == 0 else { throw Self.posixError() }  // eine schon vorhandene Datei kann weiter offen sein
        var data = try Self.lines(new)
        // Endet die Datei mitten in einer Zeile (abgebrochenes Schreiben), beginnt der Zug auf einer neuen.
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw Self.posixError() }
        var last: UInt8 = 0x0A
        if st.st_size > 0, pread(fd, &last, 1, st.st_size - 1) != 1 { throw Self.posixError() }
        if last != 0x0A { data.insert(0x0A, at: 0) }
        try handle.write(contentsOf: data)
        try handle.close()
    }

    /// Schreibt den ganzen Stand in eine neue Datei und benennt sie atomar um (ersetzt auch einen Symlink, statt ihm zu folgen).
    private func rewrite(_ url: URL) throws {
        try Self.createDirectory(for: url)
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Self.posixError() }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: Self.lines(entries))
            try handle.close()
            guard rename(tmp.path, url.path) == 0 else { throw Self.posixError() }
        } catch {
            unlink(tmp.path)
            throw error
        }
    }
}
