import Foundation
import os

/// `packs.lock.json` in `LotseHome` (V2 Aufgabe 11): je installiertem Paket Quelle, Commit, Zeitpunkt und die installierten
/// Teile mit Ziel-Namen und dem Hash dessen, was Lotse dort hingeschrieben hat. Daran erkennt Lotse, welche Teile einem
/// Paket gehören (Kollisionen, Aktualisieren) und ob sie seitdem verändert wurden (Deinstallieren lässt Geändertes stehen).
public struct PackLock: Codable, Equatable, Sendable {
    public static let fileName = "packs.lock.json"
    static let lockName = ".packs.lock"

    public struct Part: Codable, Equatable, Sendable {
        public let kind: PackPartKind
        public let name: String
        /// Was installiert wurde: Ordner-Hash (`Snapshot.hash`) bzw. Hash des MCP-Eintrags ohne Schalter; bei `link` leer.
        public let hash: String
        /// Bei `link`: Ziel der Verknüpfung.
        public let linkTarget: String?

        public init(kind: PackPartKind, name: String, hash: String, linkTarget: String? = nil) {
            self.kind = kind; self.name = name; self.hash = hash; self.linkTarget = linkTarget
        }
    }

    public struct Record: Codable, Equatable, Sendable {
        /// `PackSource.spec` (ohne `@ref`) bzw. bei `link` der Ordner.
        public let source: String
        public let kind: PackSource.Kind
        public let ref: String?
        /// Festgeschriebener Commit; nil bei `link`.
        public let commit: String?
        public let linked: Bool
        public let version: String
        public let description: String
        public let installedAt: Date
        public var parts: [Part]

        /// Herkunft für Reiter, Fenster und CLI: `github:user/repo@abc1234`, `https://…@abc1234`, „lokal: <pfad>@abc1234“ oder
        /// bei `link` „lokal: <pfad>“.
        public var origin: String {
            let short = commit.map { "@" + $0.prefix(7) } ?? ""
            let text = switch kind {
            case .github, .url: source + short
            case .local: L("lokal: %@", SkillsPath.abbreviated(source)) + (linked ? "" : short)
            }
            return ChangeText.visible(ChangeText.cleaned(text).replacingOccurrences(of: "\n", with: " "))
        }
    }

    public var version = 1
    public var packs: [String: Record] = [:]

    public init() {}

    /// Gehört die Skill einem Paket (Teil `skill/<name>` in der Lock-Datei)? Dann ist ihr Text Fremdinhalt (Freiheit-Design
    /// A1). Ist die Lock-Datei nicht lesbar, gilt jede Skill als fremd (im Zweifel markieren). Liest die Datei: nicht auf dem
    /// Main Actor aufrufen.
    public static func isPackSkill(_ name: String, in home: LotseHome) -> Bool {
        guard let lock = try? read(home) else { return true }
        return lock.packs.values.contains { $0.parts.contains { $0.kind == .skill && $0.name == name } }
    }

    /// Lesen; fehlt die Datei: leer. Kaputt, eine Verknüpfung oder nicht streng gültig (`problem`): Fehler, dann ändert
    /// Lotse nichts an Paketen. Die Datei liegt im von außen beschreibbaren Zuhause; aus ihr kommen Namen, die Lotse löscht.
    public static func read(_ home: LotseHome) throws(HomeEditor.Failure) -> PackLock {
        let file = home.root.appendingPathComponent(fileName)
        var st = stat()
        guard lstat(file.path, &st) == 0 else {
            if errno == ENOENT { return PackLock() }
            throw .text("%@ ist nicht lesbar.", fileName)
        }
        guard st.st_mode & S_IFMT == S_IFREG else { throw .text("%@ ist eine Verknüpfung oder keine normale Datei.", fileName) }
        let lock: PackLock
        do {
            let (data, _) = try Snapshot.read(file.path, limit: 1024 * 1024)
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            lock = try dec.decode(PackLock.self, from: data)
        } catch {
            throw .text("%@ ist beschädigt; korrigiere oder entferne die Datei von Hand. Nichts wurde geändert.", fileName)
        }
        if let problem = lock.problem() {
            throw HomeEditor.Failure.text("%@ ist beschädigt; korrigiere oder entferne die Datei von Hand. Nichts wurde geändert.", fileName)
                .appending(problem)
        }
        return lock
    }

    static var hashPattern: Regex<Substring> { /[0-9a-f]{64}/ }
    static var commitPattern: Regex<Substring> { /[0-9a-f]{40}|[0-9a-f]{64}/ }

    /// Strenge Prüfung (englischer Grund oder nil): Paket- und Teilnamen nach den Katalog-Regeln, Quelle wie beim
    /// Installieren lesbar und gleich geschrieben, Commit hexadezimal, Hashes hexadezimal (bei Verknüpfungen leer mit
    /// absolutem Ziel), kein Teil gehört zwei Paketen.
    func problem() -> HomeEditor.Failure? {
        typealias F = HomeEditor.Failure
        guard version == 1 else { return .text("unbekannte Version %lld", version) }
        var owned: Set<String> = []
        for (name, r) in packs.sorted(by: { $0.key < $1.key }) {
            let at = F.text("Paket „%@“:", ForeignText.line(name, limit: 64))
            guard HomeTarget.validPackName(name) else { return at.appending(.text("ungültiger Paketname")) }
            guard r.version.count <= 64, r.description.count <= SkillCatalog.maxDescriptionLength, r.parts.count <= PackManifest.maxContents else {
                return at.appending(.text("version, description oder parts zu lang"))
            }
            if r.linked {
                guard r.kind == .local, r.commit == nil, r.ref == nil, Self.isPlainAbsolutePath(r.source) else {
                    return at.appending(.text("ungültige Quelle für ein verknüpftes Paket"))
                }
            } else {
                guard let parsed = try? PackSource.parse(r.source), parsed.spec == r.source, parsed.kind == r.kind, parsed.ref == nil else {
                    return at.appending(.text("ungültige Quelle"))
                }
                guard let commit = r.commit, commit.wholeMatch(of: Self.commitPattern) != nil else { return at.appending(.text("ungültiger Commit")) }
                if let ref = r.ref { guard (try? PackSource.checkRef(ref)) != nil else { return at.appending(.text("ungültiger Ref")) } }
            }
            for p in r.parts {
                guard p.kind.validName(p.name) else { return at.appending(.text("ungültiger Teilname")) }
                if let target = p.linkTarget {
                    guard r.linked, p.kind != .mcpServer, p.hash.isEmpty, Self.isPlainAbsolutePath(target) else {
                        return at.appending(.text("ungültiges Verknüpfungsziel"))
                    }
                } else {
                    guard p.hash.wholeMatch(of: Self.hashPattern) != nil else {
                        return at.appending(.text("ungültiger Hash für %@ %@", p.kind.rawValue, p.name))
                    }
                }
                guard owned.insert("\(p.kind.rawValue)/\(p.name.lowercased())").inserted else {
                    return .text("%@ %@ steht doppelt drin", p.kind.rawValue, p.name)
                }
            }
        }
        return nil
    }

    /// Absoluter Pfad ohne „.“/„..“-Teile, doppelte „/“ und Steuerzeichen.
    static func isPlainAbsolutePath(_ path: String) -> Bool {
        path.hasPrefix("/") && path.count <= 1024 && !path.contains("//")
            && path.split(separator: "/").allSatisfy { $0 != "." && $0 != ".." }
            && path.unicodeScalars.allSatisfy { ![.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) }
    }

    func write(_ home: LotseHome) throws(HomeEditor.Failure) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        enc.dateEncodingStrategy = .iso8601
        do { try Snapshot.replaceFile(home.root.appendingPathComponent(Self.fileName), with: enc.encode(self)) } catch {
            throw .text("%@ konnte nicht geschrieben werden: %@", Self.fileName, error.localizedDescription)
        }
    }

    /// Das Paket, dem ein Teil gehört.
    func owner(_ kind: PackPartKind, _ name: String) -> String? {
        packs.first { $0.value.parts.contains { $0.kind == kind && $0.name.lowercased() == name.lowercased() } }?.key
    }

    /// Ein Paketvorgang nach dem anderen (CLI, App und Lotse-MCP-Server sind eigene Prozesse): `flock` auf `.packs.lock`.
    /// Darin darf `MCPConfigLock` genommen werden (andere Datei), aber nie umgekehrt. Geht die Sperre nicht (Verknüpfung,
    /// keine Rechte), läuft nichts.
    private static func lockFailure(_ error: SafeFS.Failure) -> HomeEditor.Failure {
        .text("Die Sperrdatei %@ lässt sich nicht öffnen: %@.", english: [lockName, error.text], localized: [lockName, error.localizedText])
    }

    static func withLock<T>(_ home: LotseHome, _ body: () throws(HomeEditor.Failure) -> T) throws(HomeEditor.Failure) -> T {
        let path = home.root.appendingPathComponent(lockName).path
        let fd = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw lockFailure(SafeFS.Failure.last) }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else { throw lockFailure(SafeFS.Failure.last) }
        }
        return try body()
    }
}

/// Herkunft eines Teils für Fenster und Reiter. `verified` nur, wenn der Teil jetzt genau das enthält, was das Paket laut
/// `packs.lock.json` dort hingelegt hat (Hash bzw. Ziel der Verknüpfung); sonst „Herkunft unbekannt“: die Lock-Datei
/// allein kann von außen geschrieben sein.
public enum PackOrigin: Equatable, Sendable {
    case verified(String)
    case unknown

    /// Kurz (Listenzeile): Herkunft oder „Herkunft unbekannt“.
    public var short: String {
        switch self {
        case .verified(let s): s
        case .unknown: L("Herkunft unbekannt")
        }
    }

    /// Mit Erklärung (Detail, Hilfe-Text).
    public var label: String {
        switch self {
        case .verified(let s): L("Aus Paket: %@", s)
        case .unknown: L("Laut packs.lock.json aus einem Paket, aber der Inhalt passt nicht dazu: Herkunft unbekannt.")
        }
    }
}

/// Pfade kurz zeigen (`~/…`).
enum SkillsPath {
    static func abbreviated(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
