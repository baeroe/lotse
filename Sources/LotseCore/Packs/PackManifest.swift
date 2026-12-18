import Foundation

/// Lotses Version für `minLotse` in Paketen (gleich `CFBundleShortVersionString` in `Resources/Info.plist`).
public enum LotseVersion {
    public static let current = "0.1.0"

    /// Vergleicht „1.2.3“-Versionen Teil für Teil (fehlende Teile zählen als 0); nil, wenn eine keine solche ist.
    public static func isAtLeast(_ required: String, current: String = current) -> Bool? {
        func parts(_ v: String) -> [Int]? {
            let p = v.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            guard (1...3).contains(p.count), p.allSatisfy({ $0 != nil && $0! >= 0 }) else { return nil }
            return p.map { $0! } + Array(repeating: 0, count: 3 - p.count)
        }
        guard let r = parts(required), let c = parts(current) else { return nil }
        return c.lexicographicallyPrecedes(r) == false
    }
}

/// Art eines Teils in einem Paket.
public enum PackPartKind: String, Codable, Sendable, CaseIterable {
    case tool, skill, mcpServer

    public var approvalKind: ApprovalKind {
        switch self {
        case .tool: .tool
        case .skill: .skill
        case .mcpServer: .mcpServer
        }
    }

    /// Gültiger Ziel-Name dieser Art: Ordnername nach `SkillCatalog.validName` (Tools, Skills) bzw. Servername
    /// `[A-Za-z0-9][A-Za-z0-9_-]{0,63}` (MCP). Nie „/“, „..“ oder etwas Absolutes.
    public func validName(_ name: String) -> Bool {
        switch self {
        case .tool, .skill: SkillCatalog.validName(name)
        case .mcpServer:
            (1...HomeEditor.maxServerNameLength).contains(name.count) && name.first.map { $0.isASCII && ($0.isLetter || $0.isNumber) } == true
                && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
        }
    }

    /// Englisch (CLI, Agenten).
    public var label: String {
        switch self {
        case .tool: "tool"
        case .skill: "skill"
        case .mcpServer: "MCP server"
        }
    }
}

/// `lotse-pack.json` im Wurzelordner eines Pakets: strenges Schema, unbekannte Felder machen es ungültig.
///
/// ```json
/// {"name": "demo", "description": "…", "version": "1.0.0", "minLotse": "0.1.0",
///  "contents": ["tools/roll-dice", "skills/ticket", "mcp/demo.json"]}
/// ```
public struct PackManifest: Equatable, Sendable {
    public static let fileName = "lotse-pack.json"
    public static let maxBytes = 64 * 1024
    public static let maxContents = 64
    static let fields: Set<String> = ["name", "description", "version", "minLotse", "contents"]

    public struct Item: Equatable, Hashable, Sendable {
        public let kind: PackPartKind
        /// Ziel-Name (Ordner bzw. Servername).
        public let name: String
        /// Pfad im Paket (`tools/x`, `skills/x`, `mcp/x.json`; `.` für eine SKILL.md im Wurzelordner).
        public let path: String
    }

    public let name: String
    public let description: String
    public let version: String
    public let minLotse: String?
    public let contents: [Item]

    public static func parse(_ data: Data) throws(HomeEditor.Failure) -> PackManifest {
        func bad(_ why: HomeEditor.Failure) -> HomeEditor.Failure { HomeEditor.Failure.text("%@ ist ungültig:", fileName).appending(why) }
        guard data.count <= maxBytes else { throw bad(.text("größer als %lld KB.", maxBytes / 1024)) }
        guard case .object(let o)? = try? JSONValue.parse(data) else { throw bad(.text("kein JSON-Objekt.")) }
        if let unknown = o.keys.sorted().first(where: { !fields.contains($0) }) {
            throw bad(.text("unbekanntes Feld „%@“ (erlaubt: name, description, version, minLotse, contents).", ForeignText.line(unknown, limit: 64)))
        }
        guard let name = o["name"]?.stringValue else { throw bad(.text("name fehlt.")) }
        guard SkillCatalog.validName(name) else {
            throw bad(.text("name „%@“ darf nur a-z, 0-9 und einzelne „-“ enthalten, höchstens %lld Zeichen.", ForeignText.line(name, limit: 64), SkillCatalog.maxNameLength))
        }
        guard let description = o["description"]?.stringValue, !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw bad(.text("description fehlt."))
        }
        guard description.count <= SkillCatalog.maxDescriptionLength, !description.contains("\0") else {
            throw bad(.text("description ist länger als %lld Zeichen.", SkillCatalog.maxDescriptionLength))
        }
        guard let version = o["version"]?.stringValue, version.wholeMatch(of: /[0-9A-Za-z][0-9A-Za-z.+-]{0,31}/) != nil else {
            throw bad(.text("version fehlt oder sieht nicht wie 1.0.0 aus."))
        }
        var minLotse: String?
        if let v = o["minLotse"] {
            guard let s = v.stringValue, let ok = LotseVersion.isAtLeast(s) else { throw bad(.text("minLotse muss eine Version wie 0.1.0 sein.")) }
            guard ok else { throw .text("Dieses Paket braucht Lotse %@ oder neuer (das hier ist %@).", s, LotseVersion.current) }
            minLotse = s
        }
        guard let list = o["contents"]?.arrayValue, !list.isEmpty else { throw bad(.text("contents muss mindestens einen Teil nennen.")) }
        guard list.count <= maxContents else { throw bad(.text("contents hat mehr als %lld Teile.", maxContents)) }
        var items: [Item] = []
        for entry in list {
            guard let path = entry.stringValue else { throw bad(.text("contents darf nur Texte enthalten.")) }
            let item = try Self.item(path)
            guard !items.contains(where: { $0.kind == item.kind && $0.name.lowercased() == item.name.lowercased() }) else {
                throw bad(.text("„%@“ steht doppelt drin.", ForeignText.line(path, limit: 80)))
            }
            items.append(item)
        }
        return PackManifest(name: name, description: description, version: version, minLotse: minLotse, contents: items)
    }

    /// `tools/<name>`, `skills/<name>` oder `mcp/<server>.json`; sonst ungültig.
    static func item(_ path: String) throws(HomeEditor.Failure) -> Item {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 2 {
            switch parts[0] {
            case "tools" where SkillCatalog.validName(parts[1]): return Item(kind: .tool, name: parts[1], path: path)
            case "skills" where SkillCatalog.validName(parts[1]): return Item(kind: .skill, name: parts[1], path: path)
            case "mcp" where parts[1].hasSuffix(".json"):
                let server = String(parts[1].dropLast(5))
                if PackPartKind.mcpServer.validName(server) { return Item(kind: .mcpServer, name: server, path: path) }
            default: break
            }
        }
        throw HomeEditor.Failure.text("%@ ist ungültig:", fileName)
            .appending(.text("„%@“ ist in contents nicht erlaubt. Nimm tools/<name>, skills/<name> oder mcp/<server>.json (Namen: a-z, 0-9 und einzelne „-“; kein „..“, keine absoluten Pfade).", ForeignText.line(path, limit: 80)))
    }
}
