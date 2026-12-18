import Foundation

/// Art eines Eintrags im bestätigten Stand. Eine neue Art ist ein neuer Fall hier plus eine `ApprovalSource`, sonst nichts.
/// Ausnahmen ohne Quelle: `settings` (die maßgeblichen Felder aus settings.json, `ApprovedSettings`; Abweichungen laufen über
/// `ApprovalRules`/`PendingRelaxation`) und `memory` (memory.md, `MemoryStore`; Abweichungen über `PendingMemory`), beide
/// nicht über `pending()`.
public enum ApprovalKind: String, Codable, Sendable, CaseIterable {
    case instructions, mcpServer, skill, tool, settings, memory, words

    /// Bis zur Bestätigung gilt die bestätigte Kopie weiter (Anweisungen, Server-Eintrag), statt dass der Eintrag inaktiv
    /// wird (Ordner mit nachladbarem oder ausführbarem Inhalt: Skills, Tools). Toolkit-Design, Entscheidung 3.
    public var keepsApprovedWhilePending: Bool {
        switch self {
        case .instructions, .mcpServer, .settings, .memory, .words: true
        case .skill, .tool: false
        }
    }
}

/// Wie sich ein Eintrag mit Schaltern (MCP-Server: `disabled`, `disabledTools`) gegenüber der bestätigten Fassung geändert
/// hat, wenn sich sonst nichts geändert hat.
public enum SwitchChange: Equatable, Sendable {
    /// Nur ab- bzw. nichts eingeschaltet: gilt sofort und wird gleich bestätigt (Toolkit-Design: Abschalten wirkt sofort).
    case offOnly
    /// Etwas wird eingeschaltet (Server oder Werkzeug): wartet auf Bestätigung wie jede andere Änderung.
    case turnsOn
}

/// Wo die Einträge einer Art auf der Platte liegen, wie ihr Inhalt gelesen und beim Verwerfen zurückgesetzt wird.
public protocol ApprovalSource: Sendable {
    var kind: ApprovalKind { get }
    /// Schlüssel, die es gerade gibt; nil, wenn die Quelle gerade nicht lesbar ist (dann bleibt ihr Stand, wie er war:
    /// eine halb gespeicherte mcp.json darf keine Bestätigungen löschen).
    func keys() -> [String]?
    /// Inhalt eines Schlüssels; nil, wenn es ihn nicht gibt.
    func snapshot(_ key: String) -> Result<Snapshot, SnapshotProblem>?
    /// „Verwerfen“: zurück auf `snapshot`; nil heißt löschen (ein neuer Eintrag).
    func restore(_ key: String, to snapshot: Snapshot?) throws
    /// Führt der Inhalt Code aus (Server-Befehl, Skript, ausführbare Datei)? Dann gibt es kein „Alle übernehmen“.
    func runsCode(_ snapshot: Snapshot) -> Bool
    /// Hat der Inhalt Schalter, deren Abschalten sofort gilt? Nur dann fragt `ApprovedState` `switchChange`.
    var hasSwitches: Bool { get }
    /// Unterscheiden sich `new` und `approved` nur in den Schaltern: wie; sonst nil.
    func switchChange(from approved: Snapshot, to new: Snapshot) -> SwitchChange?
}

public extension ApprovalSource {
    var hasSwitches: Bool { false }
    func switchChange(from approved: Snapshot, to new: Snapshot) -> SwitchChange? { nil }
}

/// `instructions.md` (eigene Anweisungen), ein Schlüssel `instructions`.
public struct InstructionsSource: ApprovalSource {
    public static let key = "instructions"
    public static let fileName = "instructions.md"
    /// Höchstlänge in Zeichen (wie bisher das Feld in settings.json); was darüber steht, geht nicht in den Prompt.
    public static let maxCharacters = 4000
    /// Größere Dateien sind ungültig.
    public static let maxBytes = 64 * 1024

    public let kind = ApprovalKind.instructions
    private let file: SingleFile

    public init(file: URL) { self.file = SingleFile(url: file, key: Self.key, fileName: Self.fileName, maxBytes: Self.maxBytes) }

    public func keys() -> [String]? { file.keys() }
    public func snapshot(_ key: String) -> Result<Snapshot, SnapshotProblem>? { file.snapshot(key) }
    public func restore(_ key: String, to snapshot: Snapshot?) throws { try file.restore(snapshot) }
    public func runsCode(_ snapshot: Snapshot) -> Bool { false }

    /// Text für den Prompt: bereinigt, auf `maxCharacters` gekürzt.
    public static func text(_ snapshot: Snapshot?) -> String {
        guard let data = snapshot?.file(fileName)?.data, let text = String(data: data, encoding: .utf8) else { return "" }
        return String(text.prefix(maxCharacters))
    }
}

/// `words.md` (eigene Wörter für die Spracherkennung, `WordList`), ein Schlüssel `words`. Bestätigt wie eigene Anweisungen:
/// Ersetzungen ändern, was beim Modell ankommt.
public struct WordsSource: ApprovalSource {
    public static let key = "words"
    public static let fileName = "words.md"

    public let kind = ApprovalKind.words
    private let file: SingleFile

    public init(file: URL) { self.file = SingleFile(url: file, key: Self.key, fileName: Self.fileName, maxBytes: WordList.maxBytes) }

    public func keys() -> [String]? { file.keys() }
    public func snapshot(_ key: String) -> Result<Snapshot, SnapshotProblem>? { file.snapshot(key) }
    public func restore(_ key: String, to snapshot: Snapshot?) throws { try file.restore(snapshot) }
    public func runsCode(_ snapshot: Snapshot) -> Bool { false }

    /// Text der bestätigten Fassung ("" ohne; kein UTF-8 ebenfalls "").
    public static func text(_ snapshot: Snapshot?) -> String {
        snapshot?.file(fileName).flatMap { String(data: $0.data, encoding: .utf8) } ?? ""
    }
}

/// Eine Datei direkt im Zuhause mit genau einem Schlüssel (Anweisungen, Wörter).
private struct SingleFile: Sendable {
    let url: URL
    let key: String
    let fileName: String
    let maxBytes: Int

    func keys() -> [String]? {
        var st = stat()
        if lstat(url.path, &st) == 0 { return [key] }
        return errno == ENOENT ? [] : nil
    }

    func snapshot(_ key: String) -> Result<Snapshot, SnapshotProblem>? {
        guard key == self.key, keys() == [key] else { return nil }
        do {
            let (data, _) = try Snapshot.read(url.path, limit: maxBytes)
            return .success(.single(fileName, data))
        } catch {
            return .failure(error)
        }
    }

    func restore(_ snapshot: Snapshot?) throws {
        if let data = snapshot?.file(fileName)?.data {
            try Snapshot.replaceFile(url, with: data)
        } else if unlink(url.path) != 0, errno != ENOENT {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}

/// Je Eintrag unter `mcpServers` in mcp.json ein Schlüssel (der Servername). Gehasht wird der ganze Eintrag als normalisiertes
/// JSON, mit `disabled`, `disabledTools` und der Erlaubnisliste `tools`: Einschalten von außen (Server, Werkzeug, Erweitern
/// oder Entfernen der Erlaubnisliste) wartet auf Bestätigung, Abschalten und Einschränken gelten sofort (`switchChange` →
/// `.offOnly`, wirksam ist immer das Strengere aus bestätigter Fassung und Platte, `strict`). `autoApprove` zählt mit, es
/// lockert Rückfragen; `prefix` zählt mit (benennt Werkzeuge um), wartet also wie jede andere Änderung.
public struct MCPServerSource: ApprovalSource {
    public static let fileName = "server.json"
    /// Schalter: Abschalten gilt sofort, Einschalten erst nach Bestätigung.
    public static let switchFields = ["disabled", "disabledTools", "tools"]

    public let kind = ApprovalKind.mcpServer
    public let file: URL
    public var hasSwitches: Bool { true }

    public init(file: URL) { self.file = file }

    /// Die Einträge der Datei; leer, wenn sie fehlt; nil, wenn sie nicht lesbar oder kein gültiges JSON ist.
    func entries() -> [String: JSONValue]? {
        var st = stat()
        guard lstat(file.path, &st) == 0 else { return errno == ENOENT ? [:] : nil }
        guard let data = try? Data(contentsOf: file), let parsed = try? MCPConfigFile.parse(data) else { return nil }
        return parsed.rawServers
    }

    public func keys() -> [String]? { entries().map { Array($0.keys).sorted() } }

    public func snapshot(_ key: String) -> Result<Snapshot, SnapshotProblem>? {
        guard let entry = entries()?[key] else { return nil }
        return .success(Self.snapshot(of: entry))
    }

    public static func snapshot(of entry: JSONValue) -> Snapshot {
        .single(fileName, (try? entry.encoded(pretty: true)) ?? Data())
    }

    /// Der bestätigte Eintrag als JSON.
    public static func entry(_ snapshot: Snapshot) -> JSONValue? {
        snapshot.file(fileName).flatMap { try? JSONValue.parse($0.data) }
    }

    /// „Verwerfen“: zurück auf die bestätigte Fassung; was auf der Platte inzwischen zusätzlich abgeschaltet ist, bleibt aus.
    public func restore(_ key: String, to snapshot: Snapshot?) throws {
        try MCPConfigLock.withLock(file) { () throws in
            var config = try MCPConfigFile.parse(Data(contentsOf: file))
            if let snapshot {
                guard let approved = Self.entry(snapshot) else { throw SnapshotProblem(ApprovalTexts.problemUnreadable) }
                config.setRaw(key, Self.strict(approved, disk: config.rawServers[key]))
            } else {
                config.setRaw(key, nil)
            }
            try config.save(to: file)
        }
    }

    /// Die bestätigte Fassung, dazu abgeschaltet, was auf der Platte abgeschaltet ist: `disabled` = bestätigt ODER Platte,
    /// `disabledTools` = Vereinigung, `tools` = Schnittmenge (eine Liste nur auf einer Seite gilt allein). Schaltet die Platte
    /// nichts zusätzlich ab, ist es genau die bestätigte Fassung.
    public static func strict(_ approved: JSONValue, disk: JSONValue?) -> JSONValue {
        guard case .object(var o) = approved, let disk else { return approved }
        if disk["disabled"]?.boolValue == true, approved["disabled"]?.boolValue != true { o["disabled"] = .bool(true) }
        let tools = toolSet(approved)
        let extra = toolSet(disk).subtracting(tools)
        if !extra.isEmpty { o["disabledTools"] = .array(tools.union(extra).sorted().map(JSONValue.string)) }
        if let narrower = allowList(disk) {
            let merged = allowList(approved).map { $0.filter(narrower.contains) } ?? narrower
            if Set(merged) != allowList(approved).map(Set.init) { o["tools"] = .array(merged.map(JSONValue.string)) }
        }
        return .object(o)
    }

    public func switchChange(from approved: Snapshot, to new: Snapshot) -> SwitchChange? {
        guard let old = Self.entry(approved), let now = Self.entry(new),
              case .object(var a) = old, case .object(var b) = now else { return nil }
        for k in Self.switchFields { a[k] = nil; b[k] = nil }
        guard a == b else { return nil }
        let turnsOn = (old["disabled"]?.boolValue == true && now["disabled"]?.boolValue != true)
            || !Self.toolSet(old).isSubset(of: Self.toolSet(now))
            || Self.widens(from: Self.allowList(old), to: Self.allowList(now))
        return turnsOn ? .turnsOn : .offOnly
    }

    private static func toolSet(_ entry: JSONValue) -> Set<String> {
        Set((entry["disabledTools"]?.arrayValue ?? []).compactMap(\.stringValue))
    }

    /// Erlaubnisliste `tools` in Dateireihenfolge; nil ohne Liste (alle). Kein gültiger Wert zählt wie eine leere Liste
    /// (nichts erlaubt), damit ein kaputter Wert nie mehr freischaltet.
    private static func allowList(_ entry: JSONValue) -> [String]? {
        guard let v = entry["tools"] else { return nil }
        return (v.arrayValue ?? []).compactMap(\.stringValue)
    }

    /// Lässt die neue Erlaubnisliste etwas zu, das die alte nicht zuließ (auch: Liste entfernt)?
    private static func widens(from old: [String]?, to new: [String]?) -> Bool {
        guard let old else { return false }
        guard let new else { return true }
        return !Set(new).isSubset(of: Set(old))
    }

    /// stdio-Server starten einen Befehl.
    public func runsCode(_ snapshot: Snapshot) -> Bool { Self.entry(snapshot)?["command"] != nil }
}

/// Ein Ordner je Schlüssel unter `root` (Skills, Tools). Versteckte Einträge und einfache Dateien in `root` zählen nicht;
/// Ordner dürfen Verknüpfungen sein.
public struct FolderSource: ApprovalSource {
    public let kind: ApprovalKind
    public let root: URL

    public init(kind: ApprovalKind, root: URL) { self.kind = kind; self.root = root }

    public func keys() -> [String]? {
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: root.path) } catch {
            // Fehlt der Ordner, gibt es keine Einträge; ist er nur gerade nicht lesbar (Volume weg), bleibt der Stand.
            return (error as NSError).code == NSFileReadNoSuchFileError ? [] : nil
        }
        return names.filter { name in
            guard !name.hasPrefix(".") else { return false }
            let path = root.appendingPathComponent(name).path
            var st = stat()
            guard lstat(path, &st) == 0 else { return false }
            if st.st_mode & S_IFMT == S_IFDIR { return true }
            // Eine Verknüpfung zählt als Ordner, auch wenn sie ins Leere zeigt (dann ist sie ungültig, nicht unsichtbar).
            return st.st_mode & S_IFMT == S_IFLNK && (SkillCatalog.canonical(path).map(SkillCatalog.isDirectory) ?? true)
        }.sorted()
    }

    public func snapshot(_ key: String) -> Result<Snapshot, SnapshotProblem>? {
        guard keys()?.contains(key) == true else { return nil }
        do { return .success(try Snapshot.folder(root.appendingPathComponent(key, isDirectory: true))) } catch { return .failure(error) }
    }

    /// „Verwerfen“ über `HomeTarget`/`SafeFS` wie Pakete und Lotses MCP-Server (Gesamt-Review I2): ersetzt den Ordner durch die
    /// Kopie (daneben bauen, dann tauschen) bzw. löscht ihn, ohne je einer Verknüpfung zu folgen. Ein Eintrag, der selbst eine
    /// Verknüpfung ist: bei „neu“ fällt nur sie weg, sonst Fehler (fremder Inhalt wird nicht beschrieben). Ist der ganze Bereich
    /// (`skills/`, `tools/`) eine Verknüpfung, liegt alles darin außerhalb von `~/.lotse`: dann ändert und löscht Lotse nichts.
    public func restore(_ key: String, to snapshot: Snapshot?) throws {
        let target = try target(key)
        if snapshot != nil, case .link = target.entry { throw SnapshotProblem(ApprovalTexts.problemLinkedRestore) }
        do throws(HomeEditor.Failure) {
            if let snapshot { try target.replace(with: snapshot.files) } else { try target.remove() }
        } catch {
            throw SnapshotProblem(error.localized)
        }
    }

    /// Bereich und Eintrag, geprüft wie bei Paketen (`HomeTarget`); `root` muss `<zuhause>/skills` bzw. `<zuhause>/tools` sein.
    func target(_ key: String) throws -> HomeTarget {
        let area: HomeTarget.Area = kind == .tool ? .tools : .skills
        guard kind == .tool || kind == .skill, root.lastPathComponent == area.rawValue else {
            throw SnapshotProblem(ApprovalTexts.problemUnreadable)
        }
        do throws(HomeEditor.Failure) {
            return try HomeTarget.resolve(entry: key, in: area, home: LotseHome(root: root.deletingLastPathComponent()))
        } catch where error == HomeTarget.areaFailure(area) {
            throw SnapshotProblem(ApprovalTexts.problemLinkedArea(area.rawValue))
        } catch {
            throw SnapshotProblem(error.localized)
        }
    }

    /// Ein Tool führt immer Code aus (auch ohne Ausführbar-Bit: es wird ausführbar, sobald man es setzt); sonst zählt das Bit.
    public func runsCode(_ snapshot: Snapshot) -> Bool { kind == .tool || snapshot.hasExecutable }
}
