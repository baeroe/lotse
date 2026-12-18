import Foundation

/// Sperrliste (Freiheit-Design A4): Orte mit Geheimnissen, die kein Werkzeug-Argument erreichen darf – in jedem Modus, ohne
/// Rückfrage. Pfade werden aufgelöst wie das Dateisystem sie sieht (`~`, `$HOME`, `file://`, `..`, Verknüpfungen über den
/// längsten vorhandenen Anfang) und ohne Groß-/Kleinschreibung in Unicode-Normalform verglichen (APFS). Für Paket B (Shell,
/// Pfad-Werkzeuge) gedacht wie für die Argumente von MCP und Skript-Tools heute.
public struct SecretPaths: Sendable {
    /// Ordner unter dem Zuhause, gesperrt mit allem darunter.
    static let homeFolders = [".ssh", ".gnupg", ".aws", ".config/gh", ".mcp-auth", "Library/Keychains", "Library/Cookies",
                              "Library/Containers/com.apple.Safari/Data/Library/Cookies", ".lotse/state", ".netrc"]
    /// Browser-Dateien (Chromium-Familie, Firefox, Safari), gesperrt überall unter `~/Library`.
    static let libraryNames: Set<String> = ["cookies", "login data", "login data for account", "web data", "cookies.sqlite",
                                            "logins.json", "key3.db", "key4.db", "signons.sqlite", "cookies.binarycookies"]
    /// Längster Text, der als Pfad gilt.
    static let maxPathLength = 1024

    let home: String
    /// Aufgelöste, verglichene Formen der gesperrten Ordner und des Bibliotheks-Ordners.
    private let folders: [String]
    private let library: String

    /// `home`: Zuhause des Nutzers; `lotseHome`: Lotses Zuhause (dessen `state/` ist gesperrt), wenn es woanders liegt.
    public init(home: String, lotseHome: String?) {
        self.home = home
        var folders = Self.homeFolders.map { Self.key(Self.resolve(home + "/" + $0, home: home)) }
        if let lotseHome { folders.append(Self.key(Self.resolve(lotseHome + "/state", home: home))) }
        self.folders = folders
        library = Self.key(Self.resolve(home + "/Library", home: home))
    }

    /// Echtes Zuhause des Nutzers und Lotses Zuhause (auch über `LOTSE_HOME`).
    public static func standard(lotseHome: LotseHome = .current) -> SecretPaths {
        SecretPaths(home: NSHomeDirectory(), lotseHome: lotseHome.root.path)
    }

    /// Ist der Pfad (absolut, mit `~`, `$HOME` oder `file://`; ein relativer nur nach Namen) ein gesperrter Ort?
    public func protects(_ raw: String) -> Bool {
        guard let expanded = Self.expand(raw, home: home) else {
            return Self.components(raw).contains(where: Self.secretName)  // relativ: die Basis kennt Lotse nicht
        }
        let path = Self.key(Self.resolve(expanded, home: home))
        if folders.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return true }
        let parts = Self.components(path)
        if parts.contains(where: Self.secretName) { return true }
        if path.hasPrefix(library + "/"), let last = parts.last, Self.libraryNames.contains(last) { return true }
        return false
    }

    /// Der erste Text-Wert in den Argumenten (auch verschachtelt), der wie ein Pfad aussieht und gesperrt ist.
    public func firstProtected(in value: JSONValue) -> String? {
        switch value {
        case .string(let s): return Self.looksLikePath(s) && protects(s) ? s : nil
        case .array(let items): return items.lazy.compactMap(firstProtected(in:)).first
        case .object(let fields): return fields.keys.sorted().lazy.compactMap { fields[$0].flatMap(firstProtected(in:)) }.first
        default: return nil
        }
    }

    /// Eine Zeile, höchstens 1024 Zeichen, und entweder absolut (`/`, `~`, `$HOME`, `file://`) oder relativ mit `/` bzw.
    /// führendem Punkt. Freitext (Leerzeichen vor dem ersten `/`, z. B. „Fix ~/.ssh/config“) ist kein Pfad.
    static func looksLikePath(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= maxPathLength, !s.contains(where: \.isNewline) else { return false }
        if ["/", "~", "$HOME", "${HOME}", "file://"].contains(where: { s.hasPrefix($0) }) { return true }
        guard !s.contains(" ") || s.hasPrefix(".") else { return false }
        return s.hasPrefix(".") || s.contains("/")
    }

    /// Geheimnis-Namen in jedem Pfadteil (schon klein geschrieben): `.env*`, `*.pem`, `*.key`, `id_*`.
    static func secretName(_ part: String) -> Bool {
        part.hasPrefix(".env") || part.hasSuffix(".pem") || part.hasSuffix(".key") || (part.hasPrefix("id_") && part.count > 3)
    }

    /// `~`, `$HOME`, `${HOME}` und `file://` zu einem absoluten Pfad; nil für relative Pfade.
    static func expand(_ raw: String, home: String) -> String? {
        if raw.hasPrefix("file://") {
            guard let url = URL(string: raw), url.isFileURL else { return nil }
            return url.path(percentEncoded: false)
        }
        for prefix in ["~", "$HOME", "${HOME}"] where raw == prefix || raw.hasPrefix(prefix + "/") {
            return home + raw.dropFirst(prefix.count)
        }
        return raw.hasPrefix("/") ? raw : nil
    }

    /// Längster vorhandener Anfang per `realpath` (Verknüpfungen, `..` darin), der Rest ohne Verknüpfungen zusammengesetzt.
    static func resolve(_ absolute: String, home: String) -> String {
        var parts = absolute.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var rest: [String] = []
        while true {
            let prefix = "/" + parts.joined(separator: "/")
            if let real = realpath(prefix, nil) {
                defer { free(real) }
                var out = String(cString: real).split(separator: "/").map(String.init)
                for part in rest.reversed() {
                    switch part {
                    case ".": continue
                    case "..": if !out.isEmpty { out.removeLast() }
                    default: out.append(part)
                    }
                }
                return "/" + out.joined(separator: "/")
            }
            guard let last = parts.popLast() else { return absolute }
            rest.append(last)
        }
    }

    /// Vergleichsform: Unicode-NFC, klein geschrieben.
    static func key(_ path: String) -> String { path.precomposedStringWithCanonicalMapping.lowercased() }

    static func components(_ path: String) -> [String] {
        key(path).split(separator: "/").map(String.init)
    }
}
