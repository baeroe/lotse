import Foundation

/// Woher ein Paket kommt (V2 Aufgabe 11, Toolkit-Design „Paket-Marketplace“), wie bei `herdr plugin install`:
/// - `github:user/repo[/pfad][@ref]` → `https://github.com/user/repo.git`
/// - `https://…[#pfad][@ref]` und `file://…[#pfad][@ref]`
/// - ein lokaler Pfad (`/…`, `~/…`, `./…`, `../…`) zu einem Git-Repo, ebenfalls mit `[#pfad][@ref]`
///
/// `@ref` ist ein Branch, Tag oder Commit; er zählt nur, wenn das letzte „@“ hinter dem letzten „/“ steht (sonst gehört es
/// zur Adresse). Andere Protokolle (ssh, git, http) gibt es nicht: git holt nur über https und file.
public struct PackSource: Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case github, url, local }

    public let kind: Kind
    /// Adresse für `git fetch` (https oder file).
    public let url: String
    /// Ordner im Repo, in dem das Paket liegt; nil: das Repo selbst.
    public let subpath: String?
    /// Gewünschter Branch/Tag/Commit; nil: Standard-Branch.
    public let ref: String?
    /// Kanonische Schreibweise ohne `@ref` (steht so in der Lock-Datei und lässt sich wieder lesen).
    public let spec: String
    /// Für lokale Quellen der aufgelöste Pfad (Anzeige „lokal: …“).
    public let localPath: String?

    /// Höchstlänge einer Quelle, eines Refs.
    static let maxLength = 2048
    static let maxRefLength = 128

    public static func parse(_ raw: String, cwd: URL? = nil,
                             home: URL = FileManager.default.homeDirectoryForCurrentUser) throws(HomeEditor.Failure) -> PackSource {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text.count <= maxLength, !text.contains("\0"),
              text.unicodeScalars.allSatisfy({ ![.control, .format].contains($0.properties.generalCategory) }) else {
            throw .text("Ungültige Paketquelle.")
        }
        if text.hasPrefix("github:") { return try github(String(text.dropFirst("github:".count))) }
        let lower = text.lowercased()
        if lower.hasPrefix("https://") || lower.hasPrefix("file://") { return try address(text) }
        if text.hasPrefix("/") || text.hasPrefix("~/") || text == "~" || text.hasPrefix("./") || text.hasPrefix("../") || text == "." {
            return try local(text, cwd: cwd, home: home)
        }
        if lower.hasPrefix("http://") || lower.hasPrefix("ssh://") || lower.hasPrefix("git://") || lower.hasPrefix("git@") {
            throw .text("Als Paketquelle gehen nur https://, file://, github:user/repo und lokale Pfade.")
        }
        throw .text("Unbekannte Paketquelle „%@“. Gib github:user/repo[/pfad][@ref], eine https://- oder file://-Git-Adresse oder einen lokalen Pfad an.", ForeignText.line(text, limit: 80))
    }

    /// `@ref` am Ende abtrennen, wenn das letzte „@“ hinter dem letzten „/“ steht.
    static func splitRef(_ text: String) throws(HomeEditor.Failure) -> (String, String?) {
        guard let at = text.lastIndex(of: "@") else { return (text, nil) }
        if let slash = text.lastIndex(of: "/"), slash > at { return (text, nil) }
        let ref = String(text[text.index(after: at)...])
        try checkRef(ref)
        return (String(text[..<at]), ref)
    }

    /// Branch, Tag oder Commit: nur `A-Za-z0-9._/-`, nicht mit „-“ oder „/“ beginnend, kein „..“.
    static func checkRef(_ ref: String) throws(HomeEditor.Failure) {
        let ok = (1...maxRefLength).contains(ref.count) && !ref.hasPrefix("-") && !ref.hasPrefix("/") && !ref.contains("..")
            && !ref.hasSuffix("/") && !ref.hasSuffix(".lock")
            && ref.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._/-".unicodeScalars.contains($0)) }
        guard ok else { throw .text("Ungültiger Ref „%@“: gib einen Branch, Tag oder Commit an.", ForeignText.line(ref, limit: 64)) }
    }

    /// Ordner im Repo: relativ, ohne „..“, versteckte oder leere Teile, höchstens 8 Ebenen.
    static func checkSubpath(_ path: String) throws(HomeEditor.Failure) -> String? {
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        if trimmed.isEmpty { return nil }
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        let ok = trimmed.utf8.count <= 255 && parts.count <= 8 && !trimmed.contains("\\")
            && parts.allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") }
        guard ok else {
            throw .text("Ungültiger Pfad im Repo „%@“: gib einen relativen Ordner wie packs/demo an (kein „..“, keine versteckten Namen).", ForeignText.line(path, limit: 80))
        }
        return trimmed
    }

    static func github(_ rest: String) throws(HomeEditor.Failure) -> PackSource {
        let (body, ref) = try splitRef(rest)
        let parts = body.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2,
              parts[0].wholeMatch(of: /[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})/) != nil,
              parts[1].wholeMatch(of: /[A-Za-z0-9._-]{1,100}/) != nil, parts[1] != ".", parts[1] != "..", !parts[1].hasPrefix(".") else {
            throw .text("Ungültige GitHub-Quelle: gib github:user/repo[/pfad][@ref] an.")
        }
        var repo = parts[1]
        if repo.hasSuffix(".git") { repo = String(repo.dropLast(4)) }
        let sub = try checkSubpath(parts.dropFirst(2).joined(separator: "/"))
        let spec = "github:\(parts[0])/\(repo)" + (sub.map { "/" + $0 } ?? "")
        return PackSource(kind: .github, url: "https://github.com/\(parts[0])/\(repo).git", subpath: sub, ref: ref, spec: spec, localPath: nil)
    }

    static func address(_ text: String) throws(HomeEditor.Failure) -> PackSource {
        let (body, ref) = try splitRef(text)
        var address = body, sub: String?
        if let hash = body.firstIndex(of: "#") {
            address = String(body[..<hash])
            sub = try checkSubpath(String(body[body.index(after: hash)...]))
        }
        guard let u = URL(string: address), let scheme = u.scheme?.lowercased() else { throw .text("Ungültige Paketadresse.") }
        if scheme == "https" {
            guard u.host?.isEmpty == false else { throw .text("Die https-Adresse braucht einen Host.") }
            guard u.user == nil, u.password == nil else {
                throw .text("Die Adresse darf keine Anmeldedaten enthalten; Lotse installiert nur öffentliche Pakete.")
            }
            guard u.query == nil else { throw .text("Die Adresse darf keine Query enthalten.") }
        } else {
            guard u.host == nil || u.host == "" || u.host == "localhost", u.path.hasPrefix("/") else {
                throw .text("Eine file://-Adresse braucht einen absoluten Pfad (file:///pfad/zum/repo).")
            }
        }
        let spec = address + (sub.map { "#" + $0 } ?? "")
        return PackSource(kind: .url, url: address, subpath: sub, ref: ref, spec: spec,
                          localPath: scheme == "file" ? u.path : nil)
    }

    static func local(_ text: String, cwd: URL?, home: URL) throws(HomeEditor.Failure) -> PackSource {
        let (body, ref) = try splitRef(text)
        var path = body, sub: String?
        if let hash = body.lastIndex(of: "#") {
            path = String(body[..<hash])
            sub = try checkSubpath(String(body[body.index(after: hash)...]))
        }
        let absolute: URL
        if path == "~" { absolute = home } else if path.hasPrefix("~/") {
            absolute = home.appendingPathComponent(String(path.dropFirst(2)))
        } else if path.hasPrefix("/") {
            absolute = URL(fileURLWithPath: path)
        } else {
            guard let cwd else { throw .text("Gib für ein lokales Paket einen absoluten Pfad an.") }
            absolute = cwd.appendingPathComponent(path)
        }
        let resolved = absolute.standardizedFileURL.path
        let url = URL(fileURLWithPath: resolved, isDirectory: true).absoluteString
        let spec = resolved + (sub.map { "#" + $0 } ?? "")
        return PackSource(kind: .local, url: url, subpath: sub, ref: ref, spec: spec, localPath: resolved)
    }

    /// Paketname für ein Skills-Repo ohne Manifest: letzter Teil des Pfads im Repo, sonst Repo- bzw. Ordnername, auf die
    /// Namensregel gebracht (klein, a-z, 0-9, „-“).
    public var derivedName: String? {
        let base: String
        if let subpath { base = (subpath as NSString).lastPathComponent } else {
            var last = (url as NSString).lastPathComponent
            if last.hasSuffix(".git") { last = String(last.dropLast(4)) }
            base = last
        }
        return Self.sanitized(base)
    }

    static func sanitized(_ text: String) -> String? {
        var out = ""
        for c in text.lowercased() {
            if c.isASCII, c.isLetter || c.isNumber { out.append(c) } else if !out.hasSuffix("-") { out.append("-") }
        }
        let trimmed = String(out.trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(SkillCatalog.maxNameLength))
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return SkillCatalog.validName(trimmed) ? trimmed : nil
    }
}
