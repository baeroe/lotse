import Foundation
import LotseCore

/// Knappe Prüfung von Argumenten gegen das `inputSchema` eines MCP-Werkzeugs, wie ein echter Server sie vor dem Ausführen
/// macht: `type` (auch Listen wie `["string","null"]`), `required`, `enum`/`const`, `pattern`, `minLength`/`maxLength`,
/// `minimum`/`maximum`, `format: date`, verschachtelte `properties`/`items`, `anyOf`/`oneOf` (eine Form muss passen).
/// `$ref` und Unbekanntes gelten als passend. Texte englisch (das Modell sieht sie, wie die Werkzeugfehler der App).
enum SchemaCheck {
    /// Probleme als „pfad: was“ (englisch); leer = gültig.
    static func problems(_ value: JSONValue, _ schema: JSONValue, path: String = "") -> [String] {
        guard let s = schema.objectValue else { return [] }
        let at = path.isEmpty ? "arguments" : path
        if s["$ref"] != nil { return [] }
        for key in ["anyOf", "oneOf"] {
            if let options = s[key]?.arrayValue, !options.isEmpty {
                let results = options.map { problems(value, $0, path: path) }
                if results.contains(where: \.isEmpty) { break }
                // Die Form mit den wenigsten Problemen erklärt den Fehler am besten.
                return results.min { $0.count < $1.count } ?? []
            }
        }
        if let types = typeList(s["type"]), !types.contains(where: { fits(value, $0) }) {
            return ["\(at): expected \(types.joined(separator: " or ")), got \(kind(value))"]
        }
        if let allowed = s["enum"]?.arrayValue, !allowed.contains(value) {
            let list = allowed.map(show).joined(separator: ", ")
            return ["\(at): \(show(value)) is not allowed (\(list))"]
        }
        if let c = s["const"], c != value { return ["\(at): must be \(show(c))"] }
        var out: [String] = []
        if let str = value.stringValue {
            if let p = s["pattern"]?.stringValue, let re = try? NSRegularExpression(pattern: p),
               re.firstMatch(in: str, range: NSRange(str.startIndex..., in: str)) == nil {
                out.append("\(at): \(show(value)) does not match \(p)")
            }
            if let min = s["minLength"]?.doubleValue, Double(str.count) < min { out.append("\(at): too short") }
            if let max = s["maxLength"]?.doubleValue, Double(str.count) > max { out.append("\(at): too long") }
            if s["format"]?.stringValue == "date",
               (try? NSRegularExpression(pattern: #"^\d{4}-\d{2}-\d{2}$"#))?.firstMatch(in: str, range: NSRange(str.startIndex..., in: str)) == nil {
                out.append("\(at): \(show(value)) is not a date (YYYY-MM-DD)")
            }
        }
        if let n = value.doubleValue {
            if let min = s["minimum"]?.doubleValue, n < min { out.append("\(at): less than \(show(.number(min)))") }
            if let max = s["maximum"]?.doubleValue, n > max { out.append("\(at): greater than \(show(.number(max)))") }
        }
        if let object = value.objectValue {
            for key in s["required"]?.arrayValue?.compactMap(\.stringValue) ?? [] where object[key] == nil || object[key] == .null {
                out.append("\(path.isEmpty ? "" : path + ".")\(key): missing")
            }
            for (key, sub) in s["properties"]?.objectValue ?? [:] {
                if let v = object[key] { out += problems(v, sub, path: path.isEmpty ? key : "\(path).\(key)") }
            }
        }
        if let array = value.arrayValue, let items = s["items"] {
            for (i, v) in array.enumerated() { out += problems(v, items, path: "\(path).\(i)") }
        }
        return out
    }

    private static func typeList(_ v: JSONValue?) -> [String]? {
        if let s = v?.stringValue { return [s] }
        return v?.arrayValue?.compactMap(\.stringValue)
    }

    private static func fits(_ v: JSONValue, _ type: String) -> Bool {
        switch (type, v) {
        case ("string", .string), ("boolean", .bool), ("object", .object), ("array", .array), ("null", .null), ("number", .number):
            true
        case ("integer", .number(let n)): n.rounded() == n
        default: false
        }
    }

    private static func kind(_ v: JSONValue) -> String {
        switch v {
        case .null: "null"
        case .bool: "boolean"
        case .number: "number"
        case .string: "string"
        case .array: "array"
        case .object: "object"
        }
    }

    private static func show(_ v: JSONValue) -> String {
        if let s = v.stringValue { return "\"\(s.prefix(60))\"" }
        return String(decoding: (try? v.encoded()) ?? Data(), as: UTF8.self)
    }
}
