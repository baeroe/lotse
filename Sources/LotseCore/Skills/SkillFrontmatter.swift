import Foundation

/// Kopf einer SKILL.md (Agent-Skills-Standard, agentskills.io): YAML zwischen zwei `---`-Zeilen. Kein YAML-Paket, nur was
/// die Standardfelder brauchen: `key: value` auf oberster Ebene, Werte in Anführungszeichen, Blockwerte mit `|` und `>` und
/// eingerückte Fortsetzungszeilen. Eingerückte Unterschlüssel (`metadata:`) landen als Text beim Oberschlüssel; Lotse
/// nutzt nur `name` und `description`.
public enum SkillFrontmatter {
    public struct Problem: Error, Equatable, Sendable {
        public let message: String
        public init(_ message: String) { self.message = message }
    }

    /// Ein Schlüssel der obersten Ebene mit dem Rest seiner Zeile und den eingerückten (und leeren) Zeilen darunter, roh.
    /// Für TOOL.md (`args` ist eine verschachtelte Abbildung, `ToolManifest`).
    public struct Entry: Equatable, Sendable {
        public let key: String
        public let value: String
        public let block: [String]
    }

    /// Felder der obersten Ebene und der Text nach dem Kopf (ohne führende Leerzeilen).
    public static func parse(_ text: String) throws(Problem) -> (fields: [String: String], body: String) {
        let (entries, body) = try parseEntries(text)
        var fields: [String: String] = [:]
        for e in entries { fields[e.key] = scalar(e.value, e.block) }
        return (fields, body)
    }

    /// Wie `parse`, aber je Schlüssel roh und in Reihenfolge (auch doppelte).
    public static func parseEntries(_ text: String) throws(Problem) -> (entries: [Entry], body: String) {
        var lines = ChangeText.normalizedLines(text)
        if let first = lines.first, first.hasPrefix("\u{FEFF}") { lines[0] = String(first.dropFirst()) }
        guard let first = lines.first, trimmed(first) == "---" else { throw Problem(L("Kopf fehlt (--- in der ersten Zeile)")) }
        guard let end = lines.indices.dropFirst().first(where: { ["---", "..."].contains(trimmed(lines[$0])) }) else {
            throw Problem(L("Kopf nicht abgeschlossen (zweites --- fehlt)"))
        }
        let body = lines[(end + 1)...].drop { trimmed($0).isEmpty }.joined(separator: "\n")
        return (entries(Array(lines[1..<end])), body)
    }

    static func entries(_ lines: [String]) -> [Entry] {
        var out: [Entry] = []
        var i = 0
        while i < lines.count {
            let line = lines[i]
            i += 1
            guard !indented(line), !trimmed(line).isEmpty, !line.hasPrefix("#"), let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            // Fortsetzung: eingerückte und leere Zeilen bis zum nächsten Schlüssel.
            var block: [String] = []
            while i < lines.count, indented(lines[i]) || trimmed(lines[i]).isEmpty {
                block.append(lines[i])
                i += 1
            }
            while block.last.map({ trimmed($0).isEmpty }) == true { block.removeLast() }
            guard !key.isEmpty, key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { continue }
            out.append(Entry(key: key, value: String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces), block: block))
        }
        return out
    }

    /// Ein Wert samt Fortsetzungszeilen.
    static func scalar(_ value: String, _ block: [String]) -> String {
        if let indicator = value.first, indicator == "|" || indicator == ">" {
            let indent = block.first { !trimmed($0).isEmpty }.map { $0.prefix { $0 == " " || $0 == "\t" }.count } ?? 0
            let lines = block.map { trimmed($0).isEmpty ? "" : String($0.dropFirst(min(indent, $0.prefix { $0 == " " || $0 == "\t" }.count))) }
            let text = indicator == "|" ? lines.joined(separator: "\n") : folded(lines)
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let rest = block.map { $0.trimmingCharacters(in: .whitespaces) }
        if let quote = value.first, quote == "\"" || quote == "'" {
            return quoted(folded([value] + rest), quote: quote)
        }
        // Einfacher Wert: „ #“ beginnt einen Kommentar, Zeilen werden wie bei `>` gefaltet.
        let plain = ([value] + rest).map { line -> String in
            if line.hasPrefix("#") { return "" }
            guard let r = line.range(of: " #") else { return line }
            return String(line[..<r.lowerBound])
        }
        return folded(plain).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Gefaltet wie YAML `>`: Zeilen eines Absatzes mit Leerzeichen verbunden, eine Leerzeile wird ein Zeilenumbruch.
    static func folded(_ lines: [String]) -> String {
        var out = ""
        var newParagraph = true
        for line in lines {
            if line.isEmpty {
                out += "\n"
                newParagraph = true
            } else {
                if !newParagraph { out += " " }
                out += line
                newParagraph = false
            }
        }
        return out
    }

    /// Inhalt zwischen den Anführungszeichen; `"…"` mit Escapes, `'…'` mit `''` für ein `'`. Fehlt das Ende, gilt der Rest.
    static func quoted(_ s: String, quote: Character) -> String {
        var out = ""
        var chars = s.dropFirst().makeIterator()
        while let c = chars.next() {
            if c == quote {
                if quote == "'", let next = chars.next() {
                    if next == "'" { out.append("'"); continue }
                }
                break
            }
            if quote == "\"", c == "\\", let e = chars.next() {
                switch e {
                case "n": out.append("\n")
                case "t": out.append("\t")
                default: out.append(e)
                }
                continue
            }
            out.append(c)
        }
        return out
    }

    private static func indented(_ line: String) -> Bool { line.first == " " || line.first == "\t" }
    private static func trimmed(_ line: String) -> String { line.trimmingCharacters(in: .whitespaces) }
}
