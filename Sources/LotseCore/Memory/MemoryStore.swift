import Foundation
import os

public enum MemoryError: Error, Equatable {
    case empty
    /// memory.md ist da, aber nicht lesbar (`MemoryStore.problem`): Lotse überschreibt sie nicht.
    case unreadable
}

extension MemoryError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .empty: nil
        case .unreadable: L("memory.md ist nicht lesbar; Lotse ändert sie nicht, bis du sie reparierst.")
        }
    }
}

/// Warum memory.md nicht gelesen werden konnte. Außer bei `link` überschreibt Lotse die Datei dann nicht (sie könnte von Hand
/// geschriebenen Text enthalten); eine Verknüpfung ersetzt ein Schreibvorgang durch eine eigene Datei, ihr Ziel bleibt unberührt.
public enum MemoryFileProblem: Error, Equatable, Sendable {
    case link, notAFile, tooLarge, notText, noAccess

    public var text: String {
        switch self {
        case .link: L("memory.md ist eine Verknüpfung; Lotse liest sie nicht.")
        case .notAFile: L("memory.md ist keine gewöhnliche Datei; Lotse liest und ändert sie nicht.")
        case .tooLarge: L("memory.md ist größer als %lld KB; Lotse liest und ändert sie nicht.", MemoryStore.maxFileBytes / 1024)
        case .notText: L("memory.md ist kein UTF-8-Text; Lotse liest und ändert sie nicht.")
        case .noAccess: L("Lotse darf memory.md nicht lesen und ändert sie darum nicht.")
        }
    }

    /// Schreiben würde Inhalt zerstören, den Lotse nicht gesehen hat.
    var blocksWriting: Bool { self != .link }
}

/// Eine Änderung von außen an memory.md, die Einträge hinzufügt oder ändert und erst nach Bestätigung gilt.
public struct PendingMemory: Equatable, Sendable {
    /// Gilt bis zur Antwort (im Prompt); die Datei behält `requested`, bis du entscheidest.
    public let strict: [String]
    /// Was in der Datei stand.
    public let requested: [String]

    public init(strict: [String], requested: [String]) {
        self.strict = strict
        self.requested = requested
    }

    /// Neue oder geänderte Einträge (ein geänderter zählt als neu, der alte als entfernt).
    public var added: [String] { MemoryStore.subtract(requested, strict) }
    public var removed: [String] { MemoryStore.subtract(strict, requested) }

    /// Die angefragte Änderung auf den wirksamen Stand `e` gesetzt: was der Nutzer seit der Frage geändert hat, bleibt;
    /// die angefragt entfernten fallen weg, die angefragt neuen kommen dazu, sofern noch nicht da.
    func relaxed(onto e: [String]) -> [String] {
        let kept = MemoryStore.subtract(e, removed)
        return kept + MemoryStore.subtract(added, kept)
    }

    /// Für das Fenster unter der Frage: jeder neue („+ “) und entfernte („− “) Eintrag, vollständig.
    public var detail: String {
        (added.map { "+ " + ChangeText.visible($0) } + removed.map { "− " + ChangeText.visible($0) }).joined(separator: "\n")
    }

    public var question: String {
        let new = added.count, gone = removed.count
        var parts = [new == 1 ? L("1 neuer oder geänderter Eintrag") : L("%lld neue oder geänderte Einträge", new)]
        if gone > 0 { parts.append(L("%lld entfernt", gone)) }
        return L("memory.md wurde von außen geändert: %@. Übernehmen?", parts.joined(separator: ", "))
    }
}

/// Gedächtnis (Gedächtnis/Verlauf-Design, Abschnitt 1): `~/.lotse/memory.md` (`LotseHome`), ein Eintrag je Zeile („- …“), 0600,
/// atomar geschrieben. Gelesen werden nur gewöhnliche Dateien bis 64 KB; ein Symlink an der Stelle wird weder gelesen noch
/// verfolgt, Schreiben ersetzt ihn durch eine eigene Datei (sonst könnte ein Link auf ~/.zshrc diese überschreiben).
/// `nil` hält es nur im Speicher (Eval, Tests).
///
/// Lockern nur nach Bestätigung, wie bei den Rückfragen: das Modell könnte memory.md über einen Editor oder ein
/// MCP-Dateiwerkzeug selbst beschreiben und so eine Anweisung dauerhaft in den Prompt bringen. Eine Änderung von außen, die
/// etwas hinzufügt oder ändert, gilt erst nach „Übernehmen“; bis dahin gilt der alte Stand (`entries`, für den Prompt). Die
/// Datei bleibt dabei, wie sie geschrieben wurde: Lotse zerstört keinen von Hand geschriebenen Text ohne deine Entscheidung
/// („Ablehnen“ schreibt den wirksamen Stand zurück). Eigene Änderungen (remember, Reiter) werden auf beide Fassungen angewandt
/// (`merge`). Reines Löschen gilt sofort. Eigene Schreibvorgänge erkennt der Store am Wert.
///
/// Mit `approved` (App) liegt der wirksame Stand zusätzlich im bestätigten Stand (Art `memory`, wie `ApprovedSettings`):
/// beim Start gilt er, nicht die Datei; was bei beendetem Lotse hinzugekommen ist, wartet im Reiter „Änderungen“, Gelöschtes
/// gilt sofort. Nur der allererste Start für dieses Zuhause (`load(firstStart: true)`, Umzug) bestätigt die Datei. Ohne
/// bestätigten Stand (approved.json kaputt, ältere Version) gilt ein leeres Gedächtnis, bis du die Einträge übernimmst; die
/// Einträge bleiben in der Datei.
/// Ohne `approved` (Prüfstand, Tests) gilt die Datei beim Start, wie sie ist.
public actor MemoryStore {
    /// Schlüssel im bestätigten Stand (Art `memory`) und Dateiname der Kopie.
    public static let approvedKey = "memory"
    static let approvedFileName = "memory.md"

    public static let maxEntryLength = 300
    /// Größere Dateien gelten als unlesbar (der letzte gute Stand bleibt).
    public static let maxFileBytes = 64 * 1024
    /// So viele Zeichen des Gedächtnisses gehen höchstens in den Prompt (je Eintrag samt „- “ und Zeilenumbruch).
    public static let promptLimit = 4000

    /// Der wirksame Stand, ältester zuerst.
    public private(set) var entries: [String] = []
    /// Änderung von außen, die auf Antwort wartet; höchstens eine.
    public private(set) var pending: PendingMemory?
    /// Beim letzten Lesen war memory.md nicht lesbar (Hinweis in Insel und Reiter); nil, wenn lesbar oder nicht vorhanden.
    public private(set) var problem: MemoryFileProblem?
    private let fileURL: URL?
    private let approved: ApprovedState?
    private let logger = Logger(subsystem: "dev.hauss.lotse", category: "memory")

    public init(fileURL: URL?, approved: ApprovedState? = nil) {
        self.fileURL = fileURL
        self.approved = approved
    }

    // MARK: Format

    /// Eine Zeile, höchstens 300 Zeichen: Zeilenumbrüche, Tabs und exotische Leerzeichen werden Leerzeichen, Unsichtbares
    /// (`ChangeText.kind`) fällt weg.
    public static func sanitize(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.unicodeScalars {
            switch u {
            case "\n", "\r", "\t", "\u{85}", "\u{2028}", "\u{2029}": out.append(" ")
            default:
                switch ChangeText.kind(u) {
                case .plain: out.append(u)
                case .invisible: break
                case .space: out.append(" ")
                }
            }
        }
        let words = String(out).split(whereSeparator: { $0 == " " })
        return String(words.joined(separator: " ").prefix(maxEntryLength))
    }

    /// Ein Eintrag je nicht leerer Zeile; ein führendes „- “ oder „* “ ist nur die Listenmarke.
    public static func parse(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).compactMap { raw in
            var line = raw.trimmingCharacters(in: .whitespaces)
            if ["-", "*"].contains(line) || line.hasPrefix("- ") || line.hasPrefix("* ") { line.removeFirst() }
            let entry = sanitize(line)
            return entry.isEmpty ? nil : entry
        }
    }

    public static func render(_ entries: [String]) -> String { entries.map { "- \($0)\n" }.joined() }

    /// Die neuesten Einträge, die in `promptLimit` passen (in ihrer Reihenfolge), und wie viele ältere herausfallen.
    public static func fitting(_ entries: [String]) -> (kept: [String], dropped: Int) {
        var used = 0
        var count = 0
        for e in entries.reversed() {
            used += e.count + 3
            if used > promptLimit { break }
            count += 1
        }
        return (Array(entries.suffix(count)), entries.count - count)
    }

    public var forPrompt: (kept: [String], dropped: Int) { Self.fitting(entries) }

    /// `a` ohne die Einträge aus `b` (je Vorkommen einmal).
    static func subtract(_ a: [String], _ b: [String]) -> [String] {
        var rest = b
        return a.filter { e in
            guard let i = rest.firstIndex(of: e) else { return true }
            rest.remove(at: i)
            return false
        }
    }

    // MARK: Lesen und Ändern

    /// Beim Start. Ohne `approved` gilt die Datei, wie sie ist. Mit `approved` gilt der bestätigte Stand und die Datei wird
    /// dagegen gewertet wie eine Änderung von außen (`reload`); `firstStart` (allererster Start für dieses Zuhause, auch nach
    /// dem Umzug) bestätigt stattdessen die Datei. Unlesbare Datei: der bestätigte Stand gilt.
    public func load(firstStart: Bool = false) {
        guard let fileURL else { return }
        pending = nil
        guard let approved else {
            entries = (try? readChecked(fileURL).get()) ?? []
            return
        }
        if firstStart {
            entries = (try? readChecked(fileURL).get()) ?? []
            record(entries)
            return
        }
        entries = Self.approvedEntries(approved) ?? []  // ohne bestätigten Stand: leer, bis du übernimmst
        reload()
    }

    /// Die bestätigten Einträge; nil, wenn nichts bestätigt ist oder die Kopie fehlt bzw. nicht zum Hash passt.
    static func approvedEntries(_ approved: ApprovedState) -> [String]? {
        guard let data = approved.approvedSnapshot(.memory, approvedKey)?.file(approvedFileName)?.data,
              let text = String(data: data, encoding: .utf8) else { return nil }
        return parse(text)
    }

    static func snapshot(_ list: [String]) -> Snapshot { .single(approvedFileName, Data(render(list).utf8)) }

    /// Den wirksamen Stand als bestätigt festhalten (nach jeder Änderung von `entries`).
    private func record(_ list: [String]) {
        guard let approved else { return }
        let s = Self.snapshot(list)
        guard approved.approvedHash(.memory, Self.approvedKey) != s.hash else { return }
        do { try approved.approveWritten(.memory, Self.approvedKey, s) } catch {
            logger.error("Bestätigtes Gedächtnis nicht gespeichert: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Werkzeug `remember` (nach Freigabe): hängt den Eintrag an; false, wenn er schon da ist.
    public func remember(_ text: String) throws -> Bool {
        let entry = Self.sanitize(text)
        guard !entry.isEmpty else { throw MemoryError.empty }
        reload()
        guard !entries.contains(entry) else { return false }
        try set(entries + [entry])
        return true
    }

    /// Reiter „Gedächtnis“: gilt sofort. Erst wird eine noch nicht geladene Änderung von außen gewertet, damit sie weder
    /// überschrieben wird (Löschen) noch unbestätigt mitgespeichert (Hinzufügen).
    public func update(_ change: @Sendable ([String]) -> [String]) throws {
        reload()
        try set(change(entries).map(Self.sanitize).filter { !$0.isEmpty })
    }

    /// Für den ConfigWatcher: Datei lesen und gegen den wirksamen Stand werten. Liefert eine neue Frage, die der Aufrufer zeigt;
    /// nil, wenn nichts zu bestätigen ist (unverändert, eigener Schreibvorgang, nur gelöscht) oder die Frage dieselbe blieb.
    /// Schreibt nie: was von außen dazukam, bleibt in der Datei stehen, bis du entscheidest (wirksam ist bis dahin `entries`).
    @discardableResult
    public func reload() -> PendingMemory? {
        guard let fileURL, case .success(let disk) = readChecked(fileURL) else { return nil }  // unlesbar: Stand und Frage bleiben
        return evaluate(disk)
    }

    /// Liest und hält `problem` fest.
    private func readChecked(_ url: URL) -> Result<[String], MemoryFileProblem> {
        let r = read(url)
        if case .failure(let p) = r { problem = p } else { problem = nil }
        return r
    }

    private func evaluate(_ disk: [String]) -> PendingMemory? {
        guard disk != entries else {
            pending = nil
            return nil
        }
        let p = PendingMemory(strict: entries, requested: disk)
        guard !p.added.isEmpty else {  // nur gelöscht: gilt sofort
            entries = disk
            pending = nil
            record(disk)
            return nil
        }
        defer { pending = p }
        return pending == p ? nil : p
    }

    /// „Übernehmen“: nur für die gerade offene Frage; false, wenn sie inzwischen ersetzt oder erledigt ist.
    public func confirm(_ p: PendingMemory) throws -> Bool {
        reload()
        guard pending == p, problem?.blocksWriting != true else { return false }
        let next = p.relaxed(onto: entries)
        pending = nil
        try set(next)
        return true
    }

    /// „Ablehnen“: nur für die gerade offene Frage (eine neuere Änderung von außen, die du noch nicht gesehen hast, bleibt
    /// unberührt); dann steht in der Datei wieder der wirksame Stand. Das Fenster schließen ohne Antwort ändert nichts.
    /// false auch, wenn die Datei inzwischen unlesbar ist (dann wird nichts geschrieben).
    @discardableResult
    public func reject(_ p: PendingMemory) throws -> Bool {
        reload()
        guard pending == p, problem?.blocksWriting != true else { return false }
        if let fileURL { try write(entries, to: fileURL) }
        pending = nil
        return true
    }

    /// Eigener neuer Stand (remember, Reiter, Übernehmen). Wartet eine Änderung von außen, wird dieselbe Änderung auch auf ihre
    /// Fassung angewandt und die Datei mit dieser zusammengeführten Fassung geschrieben: dein unbestätigter Text bleibt dort stehen.
    /// Ist die Datei unlesbar (`problem`, außer Verknüpfung), wird nichts geschrieben: `MemoryError.unreadable`.
    private func set(_ next: [String]) throws {
        if problem?.blocksWriting == true { throw MemoryError.unreadable }
        let file = pending.map { Self.merge($0.requested, from: entries, to: next) } ?? next
        if let fileURL { try write(file, to: fileURL) }
        entries = next
        record(next)
        if pending != nil { _ = evaluate(file) }
    }

    /// `requested` mit der Änderung `old` → `new`: was dabei entfernt wurde, fällt weg, was dazukam, wird angehängt (Reihenfolge
    /// der Datei bleibt).
    static func merge(_ requested: [String], from old: [String], to new: [String]) -> [String] {
        let kept = subtract(requested, subtract(old, new))
        return kept + subtract(subtract(new, old), kept)
    }

    /// Fehlt die Datei, ist das Gedächtnis leer; sonst nur gewöhnliche Dateien bis `maxFileBytes`, UTF-8, ohne Verknüpfung.
    private func read(_ url: URL) -> Result<[String], MemoryFileProblem> {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            let code = errno
            if code == ENOENT { return .success([]) }
            logger.error("Gedächtnis nicht lesbar: \(String(cString: strerror(code)), privacy: .public)")
            return .failure(code == ELOOP ? .link : code == EACCES || code == EPERM ? .noAccess : .notAFile)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else {
            logger.error("Gedächtnis: keine gewöhnliche Datei, letzter Stand bleibt")
            return .failure(.notAFile)
        }
        guard st.st_size <= Self.maxFileBytes else {
            logger.error("Gedächtnis größer als \(Self.maxFileBytes) Bytes, letzter Stand bleibt")
            return .failure(.tooLarge)
        }
        let data: Data
        do { data = try handle.read(upToCount: Self.maxFileBytes + 1) ?? Data() } catch {  // leere Datei liefert nil
            logger.error("Gedächtnis nicht lesbar: \(error.localizedDescription, privacy: .public)")
            return .failure(.noAccess)
        }
        guard data.count <= Self.maxFileBytes else { return .failure(.tooLarge) }
        guard let text = String(data: data, encoding: .utf8) else {
            logger.error("Gedächtnis kein UTF-8, letzter Stand bleibt")
            return .failure(.notText)
        }
        return .success(Self.parse(text))
    }

    /// Über eine Temp-Datei (0600) und rename auf den Pfad selbst: ein Symlink dort wird ersetzt, nicht verfolgt.
    private func write(_ list: [String], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            guard fchmod(fd, 0o600) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            try handle.write(contentsOf: Data(Self.render(list).utf8))
            try handle.close()
            guard rename(tmp.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            unlink(tmp.path)
            throw error
        }
    }
}
