import Foundation

/// Seatbelt-Profil für `shell` (Freiheit-Design B2). Der Kern setzt die Grenzen durch, nicht das Modell:
///
/// - Lesen überall außer der Sperrliste (`SecretPaths.seatbeltRules`, eine Quelle für Argumente und Shell),
/// - Schreiben, Löschen, Überschreiben nur im Scratchpad (und auf `/dev/null` & Co.),
/// - mit `write` zusätzlich nur **Anlegen** in Schreibtisch, Downloads, Dokumente (`file-write-create`: neue Dateien und
///   Ordner, Inhalt im selben `open`; kein Überschreiben, Anhängen, Löschen, Umbenennen),
/// - ohne `network` kein Netz (auch kein DNS),
/// - nie: `open`/LaunchServices, AppleEvents an andere Apps, Schlüsselbund, `nsurlsessiond`, Kurzbefehle.
public struct ShellSandbox: Sendable {
    public static let executable = "/usr/bin/sandbox-exec"
    /// Ordner unter dem Zuhause, in denen `write` Neues anlegen darf.
    static let userFolders = ["Desktop", "Downloads", "Documents"]
    /// Mach-Dienste, über die ein Prozess ohne eigenes Netz oder Dateirecht doch an Geheimnisse oder hinaus käme.
    static let blockedServices = ["com.apple.SecurityServer", "com.apple.securityd.xpc", "com.apple.security.agent",
                                  "com.apple.nsurlsessiond", "com.apple.nsurlsessiond.NSURLSessionProxyService"]

    /// Scratchpad, aufgelöst (so vergleicht Seatbelt).
    public let scratch: String
    public let home: String
    public let secrets: SecretPaths

    public init(scratch: String, home: String, secrets: SecretPaths) {
        self.scratch = scratch; self.home = home; self.secrets = secrets
    }

    /// Schreibtisch, Downloads, Dokumente, aufgelöst (iCloud-Ordner über ihre Verknüpfung eingeschlossen).
    public var userFolders: [String] { Self.userFolders.map { SecretPaths.resolve(home + "/" + $0, home: home) } }

    public func profile(_ access: ShellAccess) -> String {
        var lines = ["(version 1)", "(allow default)", secrets.seatbeltRules(), "(deny file-write*)"]
        lines.append("(allow file-write* (subpath \(Self.quoted(scratch))) (literal \"/dev/null\") (literal \"/dev/zero\") "
            + "(literal \"/dev/tty\") (literal \"/dev/dtracehelper\") (regex #\"^/dev/fd/\"))")
        if access.write {
            lines.append("(allow file-write-create file-write-xattr " + userFolders.map { "(subpath \(Self.quoted($0)))" }.joined(separator: " ") + ")")
        }
        if !access.network { lines.append("(deny network*)") }
        lines.append("(deny lsopen)")
        lines.append("(deny appleevent-send)")
        lines.append("(deny mach-lookup " + Self.blockedServices.map { "(global-name \"\($0)\")" }.joined(separator: " ") + ")")
        lines.append("(deny process-exec (literal \"/usr/bin/shortcuts\"))")
        return lines.joined(separator: "\n")
    }

    /// SBPL-Zeichenkette: `\` und `"` maskiert, Steuerzeichen (kommen in echten Pfaden nicht vor) als `?`.
    static func quoted(_ s: String) -> String {
        var out = "\""
        for c in s {
            switch c {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case _ where c.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }): out += "?"
            default: out.append(c)
            }
        }
        return out + "\""
    }

    /// Ob `sandbox-exec` da ist; ohne läuft die Shell nicht (nie ohne Sandbox).
    public static var available: Bool { FileManager.default.isExecutableFile(atPath: executable) }
}
