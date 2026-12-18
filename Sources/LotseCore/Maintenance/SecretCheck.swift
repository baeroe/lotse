import Foundation

/// Geheimnisse in mcp.json nur als `${NAME}`-Verweis (Lotse-MCP-Server, V2 Aufgabe 10). mcp.json ist Klartext, und was ein
/// Agent hineinschreibt, steht auch in seinem Verlauf; der Wert gehört in den Schlüsselbund (Reiter „MCP-Server“), die Datei
/// nennt nur den Namen. Darum:
/// - **Ablehnen**, wenn der Ort sicher ein Geheimnis trägt (Umgebungsvariable oder Header mit Namen wie `…TOKEN`,
///   `Authorization`, Query-Parameter wie `api_key`, Anmeldedaten in der URL) und dort ein wörtlicher Wert steht, oder wenn
///   irgendwo ein Wert mit bekanntem Token-Präfix steht (`ghp_`, `sk-`, `xoxb-`, `AKIA` …).
/// - **Warnen** (geschrieben wird trotzdem), wenn ein Wert sonst nur so aussieht (lang, Buchstaben und Ziffern gemischt,
///   zufällig verteilt): das trifft auch IDs und Prüfsummen, und der Eintrag wartet ohnehin auf Bestätigung mit Diff.
public enum SecretCheck {
    public enum Finding: Equatable, Sendable {
        /// Abgelehnt: Grund (englisch fürs Modell, dazu in der Oberflächensprache).
        case reject(HomeEditor.Failure)
        /// Geschrieben, aber mit Hinweis.
        case warn(HomeEditor.Failure)
    }

    static var referencePattern: Regex<Substring> { /\$\{[A-Za-z_][A-Za-z0-9_]*\}/ }

    /// `${NAME}`-Verweise (Namensregel der Schlüsselbund-Secrets).
    public static func references(_ value: String) -> [String] {
        value.matches(of: referencePattern).map { String($0.output.dropFirst(2).dropLast()) }
    }

    /// Der Wert ohne seine Verweise.
    static func literal(_ value: String) -> String { value.replacing(referencePattern, with: " ") }

    /// Bekannte Präfixe echter Tokens (GitHub, GitLab, OpenAI/Anthropic/Stripe, Slack, AWS, Google, Hugging Face, npm, PyPI).
    static let tokenPrefixes = ["ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat_", "glpat-", "sk-", "sk_live_", "sk_test_",
                                "rk_live_", "xoxb-", "xoxp-", "xoxa-", "xoxs-", "xapp-", "AKIA", "ASIA", "AIza", "ya29.", "hf_",
                                "npm_", "pypi-"]

    /// Wörter in Namen, die auf ein Geheimnis deuten (ganze Wörter, klein geschrieben). „auth“ nur als eigenes Wort, damit
    /// `GIT_AUTHOR_NAME` oder `OAUTH_AUTHORIZE_URL` nicht zählen; „session“ allein nicht (`SESSION_TIMEOUT`).
    static let sensitiveWords: Set<String> = ["token", "tokens", "secret", "secrets", "password", "passwd", "pass", "pwd",
                                              "passphrase", "apikey", "auth", "authorization", "credential", "credentials",
                                              "cookie", "bearer", "pat", "sig", "signature", "key", "privatekey", "accesskey"]
    /// Endungen zusammengeschriebener Wörter (`ACCESSTOKEN`, `dbpassword`).
    static let sensitiveEndings = ["token", "secret", "password", "passwd", "apikey", "accesskey", "privatekey"]
    /// Letzte Wörter, die einen Ort statt eines Geheimnisses benennen (`OAUTH_TOKEN_URL`, `--auth-url`, `TOKEN_FILE`): dort
    /// steht eine Adresse oder ein Pfad, Adressen prüft `checkURL`.
    static let locationWords: Set<String> = ["url", "urls", "uri", "endpoint", "host", "path", "file", "dir"]

    /// Wörter eines Namens: getrennt an allem außer Buchstaben und Ziffern und beim Wechsel von klein auf groß (`apiKey`).
    static func nameWords(_ name: String) -> [String] {
        var words: [String] = [], current = ""
        var previousLower = false
        for c in name {
            guard c.isLetter || c.isNumber else {
                if !current.isEmpty { words.append(current) }
                current = ""; previousLower = false
                continue
            }
            if c.isUppercase, previousLower, !current.isEmpty { words.append(current); current = "" }
            current.append(c)
            previousLower = c.isLowercase || c.isNumber
        }
        if !current.isEmpty { words.append(current) }
        return words.map { $0.lowercased() }
    }

    /// Name einer Umgebungsvariable, eines Headers, Schalters oder Query-Parameters, der ein Geheimnis erwarten lässt. Ziffern
    /// am Wortende zählen nicht (`GITHUB_TOKEN2`, `PASSWORD1`); endet der Name mit einem Ort (`…_URL`, `…_FILE`), nicht.
    public static func isSensitiveName(_ name: String) -> Bool {
        let words = nameWords(name).map { String($0.reversed().drop(while: \.isNumber).reversed()) }.filter { !$0.isEmpty }
        if let last = words.last, locationWords.contains(last) { return false }
        return words.contains { w in sensitiveWords.contains(w) || sensitiveEndings.contains { w.hasSuffix($0) } }
    }

    /// Wörter vor einem Verweis, die kein Geheimnis sind (`Authorization: Bearer ${TOKEN}`).
    static let schemeWords: Set<String> = ["bearer", "basic", "token", "digest"]

    /// Wert an einem Ort, der sicher ein Geheimnis trägt: erlaubt sind leer, Verweise mit höchstens einem Schema-Wort davor
    /// (`Bearer ${TOKEN}`; `${X}hunter2` nicht), Pfade zu Dateien (`/…`, `~/…`, `./…`) und Schalterwerte wie `true`/`1`.
    /// Adressen nicht (`PASSWORD=https://hunter2`); Namen für Adressen wie `OAUTH_TOKEN_URL` sind kein Geheimnis-Ort.
    static func isHarmlessSensitiveValue(_ value: String) -> Bool {
        let v = value.trimmingCharacters(in: .whitespaces)
        if v.isEmpty { return true }
        if !references(v).isEmpty {
            return literal(v).split(whereSeparator: \.isWhitespace).allSatisfy { schemeWords.contains($0.lowercased()) }
        }
        if (v.hasPrefix("/") || v.hasPrefix("~/") || v.hasPrefix("./")) && !v.contains(where: \.isWhitespace) { return true }
        return ["true", "false", "yes", "no", "on", "off", "0", "1"].contains(v.lowercased())
    }

    /// Wörter eines Werts (getrennt an Leerraum und Trennzeichen wie `=`, `&`, `?`, `,`, `;`, Anführungszeichen).
    static func chunks(_ value: String) -> [String] {
        value.split { $0.isWhitespace || "=&?,;:\"'<>()[]{}|".contains($0) }.map(String.init)
    }

    /// Bekanntes Token-Präfix mit genug Zeichen dahinter, oder ein JWT (`eyJ…` mit zwei Punkten).
    static func hasTokenPrefix(_ chunk: String) -> Bool {
        if chunk.hasPrefix("eyJ"), chunk.filter({ $0 == "." }).count == 2, chunk.count >= 30 { return true }
        return tokenPrefixes.contains { chunk.hasPrefix($0) && chunk.count >= $0.count + 12 }
    }

    /// Sieht wie ein zufälliger Schlüssel aus: mindestens 20 Zeichen aus `[A-Za-z0-9_+/=.~-]`, Buchstaben und Ziffern gemischt,
    /// kein Pfad, hohe Entropie (mindestens 3,5 Bit je Zeichen).
    static func looksLikeToken(_ chunk: String) -> Bool {
        if hasTokenPrefix(chunk) { return true }
        guard chunk.count >= 20, !chunk.hasPrefix("/"), !chunk.hasPrefix("-"),
              chunk.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) && $0.isASCII || "_+/=.~-".unicodeScalars.contains($0) }),
              chunk.contains(where: \.isLetter), chunk.contains(where: \.isNumber) else { return false }
        // Pfade und Paketnamen (mehrere „/“ oder „.“-getrennte Wörter) sind keine Schlüssel.
        if chunk.filter({ $0 == "/" }).count >= 2 { return false }
        return entropy(chunk) >= 3.5
    }

    static func entropy(_ s: String) -> Double {
        var counts: [Character: Int] = [:]
        for c in s { counts[c, default: 0] += 1 }
        let n = Double(s.count)
        return counts.values.reduce(0) { acc, c in let p = Double(c) / n; return acc - p * log2(p) }
    }

    /// Prüft einen Wert an `place` (für die Meldung, z. B. `env.GITHUB_TOKEN`); `sensitive`: der Ort trägt sicher ein Geheimnis.
    /// http(s)-Adressen prüft zusätzlich `checkURL` (Anmeldedaten, Query).
    public static func check(_ value: String, place: String, sensitive: Bool) -> Finding? {
        if sensitive, !isHarmlessSensitiveValue(value) {
            return .reject(.text("%@ enthält einen wörtlichen Wert, der wie ein Geheimnis aussieht. Lotse nimmt keine Geheimnisse in mcp.json: speichere den Wert in Lotse (Einstellungen › MCP-Server › Secrets) unter einem Namen wie MY_TOKEN und schreib hier ${MY_TOKEN}.", place))
        }
        let v = value.trimmingCharacters(in: .whitespaces), lower = v.lowercased()
        if (lower.hasPrefix("https://") || lower.hasPrefix("http://")) && !v.contains(where: \.isWhitespace) {
            return checkURL(v, place: place).first
        }
        return checkText(value, place: place)
    }

    /// Token-Präfixe (ablehnen) und zufällig aussehende Wörter (warnen) im Wert ohne seine Verweise.
    static func checkText(_ value: String, place: String) -> Finding? {
        let words = chunks(literal(value))
        if words.contains(where: hasTokenPrefix) {
            return .reject(.text("%@ enthält etwas, das wie ein Zugangs-Token aussieht. Lotse nimmt keine Geheimnisse in mcp.json: speichere es in Lotse (Einstellungen › MCP-Server › Secrets) unter einem Namen wie MY_TOKEN und schreib stattdessen ${MY_TOKEN}.", place))
        }
        if words.contains(where: looksLikeToken) {
            return .warn(.text("%@ könnte ein Geheimnis sein. Wenn ja, speichere es im Schlüsselbund von Lotse und schreib stattdessen ${NAME}: mcp.json ist Klartext.", place))
        }
        return nil
    }

    /// Prüft eine URL: Anmeldedaten vor dem Host und Query-Parameter mit Geheimnis-Namen nur als Verweis, sonst wie `check`.
    /// Von Hand zerlegt: `${NAME}` ist kein gültiges URL-Zeichen, `URLComponents` lehnte solche Adressen ab.
    public static func checkURL(_ url: String, place: String) -> [Finding] {
        var out: [Finding] = []
        let parts = URLParts(url)
        if let userinfo = parts.userinfo, !isHarmlessSensitiveValue(userinfo.replacingOccurrences(of: ":", with: " ")) {
            out.append(.reject(.text("%@ enthält Anmeldedaten vor dem Host. Lotse nimmt keine Geheimnisse in mcp.json: speichere sie in Lotse (Einstellungen › MCP-Server › Secrets) und nimm stattdessen einen Header mit ${NAME}.", place)))
        }
        for (name, value) in parts.query where isSensitiveName(name) && !isHarmlessSensitiveValue(value) {
            out.append(.reject(.text("%@: Der Query-Parameter „%@“ enthält einen wörtlichen Wert, der wie ein Geheimnis aussieht. Speichere den Wert in Lotse (Einstellungen › MCP-Server › Secrets) und schreib stattdessen ${NAME}.", place, name)))
        }
        if out.isEmpty, let finding = checkText(url, place: place) { out.append(finding) }
        return out
    }

    /// Die Teile einer Adresse, die Geheimnisse tragen können.
    struct URLParts {
        /// Alles vor dem letzten „@“ im Authority-Teil.
        var userinfo: String?
        /// Query-Parameter (Name, Wert), Prozent-Kodierung aufgelöst.
        var query: [(String, String)] = []
        /// Schema, Host und Pfad ohne Anmeldedaten, Query und Fragment.
        var stripped: String

        init(_ url: String) {
            let schemeEnd = url.range(of: "://")
            let scheme = schemeEnd.map { String(url[..<$0.upperBound]) } ?? ""
            let rest = schemeEnd.map { url[$0.upperBound...] } ?? Substring(url)
            let beforeQuery = rest.prefix { $0 != "?" && $0 != "#" }
            let authority = beforeQuery.prefix { $0 != "/" }
            var host = authority
            if let at = authority.lastIndex(of: "@") {
                userinfo = String(authority[..<at])
                host = authority[authority.index(after: at)...]
            }
            stripped = scheme + host + beforeQuery.dropFirst(authority.count)
            if let q = rest.firstIndex(of: "?") {
                let query = rest[rest.index(after: q)...].prefix { $0 != "#" }
                for pair in query.split(separator: "&") {
                    let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                    let decode = { (s: Substring) in String(s).removingPercentEncoding ?? String(s) }
                    self.query.append((decode(kv[0]), kv.count > 1 ? decode(kv[1]) : ""))
                }
            }
        }
    }
}
