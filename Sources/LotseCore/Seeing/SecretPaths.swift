import Foundation

/// Sperrliste (Freiheit-Design A4): Orte mit Geheimnissen, die kein Werkzeug-Argument erreichen darf – in jedem Modus, ohne
/// Rückfrage. Pfade werden aufgelöst wie das Dateisystem sie sieht (`~`, `$HOME`, `file://`, `..`, Verknüpfungen über den
/// längsten vorhandenen Anfang) und ohne Groß-/Kleinschreibung in Unicode-Normalform verglichen (APFS). Gilt für die Argumente
/// von MCP- und Skript-Tools und, als Lese-Verbot im Profil der Shell (`seatbeltRules`), für alles, was die Shell liest.
public struct SecretPaths: Sendable {
    /// Ordner und Dateien unter dem Zuhause, gesperrt mit allem darunter.
    static let homeFolders = [".ssh", ".gnupg", ".aws", ".config/gh", ".mcp-auth", "Library/Keychains", "Library/Cookies",
                              "Library/Containers/com.apple.Safari/Data/Library/Cookies", ".lotse/state", ".netrc",
                              ".kube/config", ".git-credentials", ".npmrc", ".docker/config.json", ".pypirc", ".config/op",
                              ".password-store"]
    /// Öffentliche Zertifikatsbündel tragen `.pem` im Namen, sind aber kein Geheimnis; ohne sie geht in der Shell kein HTTPS
    /// (`curl` liest `/etc/ssl/cert.pem`, Python `certifi/cacert.pem`).
    static let publicNames: Set<String> = ["cert.pem", "cacert.pem", "cacerts.pem", "ca-bundle.pem", "ca-certificates.pem", "tls-ca-bundle.pem"]
    /// Browser-Dateien (Chromium-Familie, Firefox, Safari), gesperrt überall unter `~/Library`.
    static let libraryNames: Set<String> = ["cookies", "login data", "login data for account", "web data", "cookies.sqlite",
                                            "logins.json", "key3.db", "key4.db", "signons.sqlite", "cookies.binarycookies"]
    /// Längster Text, der als Pfad gilt.
    static let maxPathLength = 1024

    let home: String
    /// Aufgelöste Formen der gesperrten Ordner und des Bibliotheks-Ordners (für Seatbelt), dazu ihre Vergleichsformen.
    private let resolvedFolders: [String]
    private let resolvedLibrary: String
    private let folders: [String]
    private let library: String

    /// `home`: Zuhause des Nutzers; `lotseHome`: Lotses Zuhause (dessen `state/` ist gesperrt), wenn es woanders liegt.
    public init(home: String, lotseHome: String?) {
        self.home = home
        var resolved = Self.homeFolders.map { Self.resolve(home + "/" + $0, home: home) }
        if let lotseHome { resolved.append(Self.resolve(lotseHome + "/state", home: home)) }
        resolvedFolders = resolved
        folders = resolved.map(Self.key)
        resolvedLibrary = Self.resolve(home + "/Library", home: home)
        library = Self.key(resolvedLibrary)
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
        if let last = parts.last, Self.publicNames.contains(last) { return false }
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

    // MARK: Seatbelt (Shell, Freiheit-Design B2)

    /// Dieselben Regeln als Seatbelt-Profil-Teil: Lese-Verbot für die gesperrten Orte, danach die öffentlichen
    /// Zertifikatsbündel wieder frei (in Seatbelt gilt die spätere Regel). Groß-/Kleinschreibung über Zeichenklassen; Seatbelt
    /// vergleicht den aufgelösten Pfad der Datei, Verknüpfungen und harte Links helfen also nicht.
    public func seatbeltRules() -> String {
        var filters = resolvedFolders.map { "(regex #\"^\(Self.pattern($0))(/|$)\")" }
        filters.append(#"(regex #"/\.[Ee][Nn][Vv][^/]*(/|$)")"#)
        filters.append(#"(regex #"/[^/]*\.[Pp][Ee][Mm](/|$)")"#)
        filters.append(#"(regex #"/[^/]*\.[Kk][Ee][Yy](/|$)")"#)
        filters.append(#"(regex #"/[Ii][Dd]_[^/]+(/|$)")"#)
        let names = Self.libraryNames.sorted().map(Self.pattern).joined(separator: "|")
        filters.append("(regex #\"^\(Self.pattern(resolvedLibrary))/(.*/)?(\(names))$\")")
        let publicNames = Self.publicNames.sorted().map(Self.pattern).joined(separator: "|")
        // Nur der Inhalt (und das Auflisten eines Ordners): Name, Größe und Datum bleiben sichtbar, damit `ls -l`, `find`
        // und `du` in Ordnern mit `.env` oder Keynote-`.key` funktionieren.
        return "(deny file-read-data\n  " + filters.joined(separator: "\n  ") + ")\n"
            + "(allow file-read-data (regex #\"/(\(publicNames))$\"))"
    }

    /// Text als Seatbelt-Regex: Sonderzeichen maskiert, Buchstaben als `[Aa]`; Anführungszeichen und Steuerzeichen werden zu
    /// `.` (passt auf mehr, sperrt also eher mehr; im Literal `#"…"` gäbe es dafür keine sichere Maskierung).
    static func pattern(_ text: String) -> String {
        var out = ""
        for c in text {
            if c.isASCII, c.isLetter, let lower = c.lowercased().first, let upper = c.uppercased().first, lower != upper {
                out += "[\(upper)\(lower)]"
            } else if c == "\"" || c.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
                out += "."
            } else if "\\.^$|?*+()[]{}#".contains(c) {
                out += "\\" + String(c)
            } else {
                out.append(c)
            }
        }
        return out
    }

    /// Vergleichsform: Unicode-NFC, klein geschrieben.
    static func key(_ path: String) -> String { path.precomposedStringWithCanonicalMapping.lowercased() }

    static func components(_ path: String) -> [String] {
        key(path).split(separator: "/").map(String.init)
    }
}
