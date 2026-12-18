import Foundation

/// Dateien und Ziele, die ein Aufruf nennt, für die Rückfrage-Karte (Freiheit-Design B3): „Datei: bericht.pdf (1,2 MB)“ und
/// „Geht an: files.example“. Nur Anzeige, keine Sicherheitsgrenze (die setzen Sperrliste und Sandbox).
public enum FileMentions {
    public struct File: Equatable, Sendable {
        public let path: String
        public let bytes: Int64
        public var name: String { (path as NSString).lastPathComponent }
    }

    /// Höchstens so viele Dateien je Aufruf.
    static let limit = 5

    /// Text-Werte der Argumente (auch verschachtelt), die wie ein absoluter Pfad aussehen und auf eine reguläre Datei zeigen.
    public static func files(in value: JSONValue, home: String) -> [File] {
        var out: [File] = []
        func walk(_ v: JSONValue) {
            switch v {
            case .string(let s) where SecretPaths.looksLikePath(s): if let f = file(s, home: home, base: nil) { out.append(f) }
            case .array(let items): items.forEach(walk)
            case .object(let fields): fields.keys.sorted().forEach { fields[$0].map(walk) }
            default: break
            }
        }
        walk(value)
        return unique(out)
    }

    /// Wörter eines Shell-Befehls, die auf eine reguläre Datei zeigen (auch `-F file=@pfad`, `@pfad`); relative gegen `base`.
    public static func files(inCommand command: String, home: String, base: String) -> [File] {
        let words = command.split(whereSeparator: { $0.isWhitespace || $0 == ";" || $0 == "|" || $0 == "&" }).map { word -> String in
            var w = String(word).trimmingCharacters(in: CharacterSet(charactersIn: "'\"()<>"))
            if let at = w.lastIndex(of: "@") { w = String(w[w.index(after: at)...]) }
            if let eq = w.firstIndex(of: "="), !w.hasPrefix("/"), !w.hasPrefix("~") { w = String(w[w.index(after: eq)...]) }
            return w.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
        }
        return unique(words.filter { !$0.isEmpty && !$0.hasPrefix("-") && !$0.contains("://") }.compactMap { file($0, home: home, base: base) })
    }

    /// Hosts der http(s)-Adressen in einem Befehl, in Reihenfolge, ohne Doppel.
    public static func hosts(inCommand command: String) -> [String] {
        var seen = Set<String>()
        return command.split(whereSeparator: { $0.isWhitespace || "'\"<>()".contains($0) }).compactMap { word -> String? in
            let w = String(word)
            guard let r = w.range(of: "https?://", options: .regularExpression),
                  let host = URL(string: String(w[r.lowerBound...]))?.host?.lowercased(), !host.isEmpty else { return nil }
            return seen.insert(host).inserted ? host : nil
        }
    }

    /// Zeilen für die Karte: je Datei Name und Größe, dazu das Ziel (nur, wenn Dateien genannt sind).
    public static func lines(_ files: [File], target: String?) -> [String] {
        guard !files.isEmpty else { return [] }
        let f = ByteCountFormatter()
        f.countStyle = .file
        var out = files.map { L("Datei: %@ (%@)", ChangeText.visible(ForeignText.line($0.name, limit: 80)), f.string(fromByteCount: $0.bytes)) }
        if let target { out.append(L("Geht an: %@", target)) }
        return out
    }

    /// Absolute Form (`~`, `$HOME`, `file://`; relativ nur mit `base`), wenn dort eine reguläre Datei liegt (Verknüpfungen
    /// verfolgt, wie das Programm sie lesen würde).
    static func file(_ raw: String, home: String, base: String?) -> File? {
        guard !raw.isEmpty, raw.count <= SecretPaths.maxPathLength else { return nil }
        let path: String
        if let p = SecretPaths.expand(raw, home: home) { path = p }
        else if let base, !raw.contains("\n") { path = base + "/" + raw }
        else { return nil }
        var st = stat()
        guard stat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return nil }
        return File(path: (path as NSString).standardizingPath, bytes: Int64(st.st_size))
    }

    private static func unique(_ files: [File]) -> [File] {
        var seen = Set<String>()
        return Array(files.filter { seen.insert($0.path).inserted }.prefix(limit))
    }
}
