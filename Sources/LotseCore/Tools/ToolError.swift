import Foundation

/// Fehlertexte, die das Modell als Werkzeugergebnis sieht: was falsch war (Feld, erwartet, bekommen) und was jetzt zu tun ist.
/// Ein Format für alle Argumentprüfungen (eingebaute Werkzeuge, Skript-Tools, Lotse als MCP-Server) und kurze Hinweise für
/// Ablehnung, unbekannte Werkzeuge und Fehler von MCP-Servern. Englisch, einzeilig, Werte des Modells bereinigt und gekürzt.
public enum ToolError {
    /// Ein Problem mit einem Argument.
    public struct Problem: Equatable, Sendable {
        public enum Issue: Equatable, Sendable {
            /// Pflichtfeld fehlt; `hint`: was hineingehört bzw. woher der Wert kommt.
            case missing(hint: String?)
            /// Falscher Typ oder falsche Form, z. B. „an integer“, „a local time HH:MM or an ISO 8601 date-time“.
            case type(expected: String, got: JSONValue?)
            /// Nicht in der erlaubten Liste.
            case notAllowed([String], got: JSONValue?)
            /// Außerhalb der Grenzen, z. B. „an integer from 1 to 1440“.
            case range(String, got: JSONValue?)
            /// Kein Parameter dieses Werkzeugs.
            case unknown(allowed: [String])
            /// Freier Text nach dem Feldnamen (englisch, von Lotse formuliert).
            case other(String)
        }

        public var field: String
        public var issue: Issue

        public init(_ field: String, _ issue: Issue) {
            self.field = field
            self.issue = issue
        }

        public static func missing(_ field: String, _ hint: String? = nil) -> Problem { Problem(field, .missing(hint: hint)) }
        public static func type(_ field: String, _ expected: String, got: JSONValue?) -> Problem { Problem(field, .type(expected: expected, got: got)) }
        public static func notAllowed(_ field: String, _ allowed: [String], got: JSONValue?) -> Problem { Problem(field, .notAllowed(allowed, got: got)) }
        public static func range(_ field: String, _ range: String, got: JSONValue?) -> Problem { Problem(field, .range(range, got: got)) }
        public static func unknown(_ field: String, allowed: [String]) -> Problem { Problem(field, .unknown(allowed: allowed)) }
        public static func other(_ field: String, _ text: String) -> Problem { Problem(field, .other(text)) }

        var text: String {
            let name = ForeignText.line(field, limit: 40)
            return switch issue {
            case .missing(let hint): "\(name) is missing (required)" + (hint.map { ": \($0)" } ?? "")
            case .type(let expected, let got): "\(name) must be \(expected)" + ToolError.got(got)
            case .notAllowed(let allowed, let got): "\(name) must be one of \(ToolError.list(allowed))" + ToolError.got(got)
            case .range(let range, let got): "\(name) must be \(range)" + ToolError.got(got)
            case .unknown(let allowed): "\(name) is not a parameter of this tool (allowed: \(allowed.isEmpty ? "none" : ToolError.list(allowed)))"
            case .other(let text): "\(name) \(text)"
            }
        }
    }

    /// Höchstens so viele Probleme in einer Meldung (der Rest ist meist eine Folge der ersten).
    static let maxProblems = 5

    /// „Invalid arguments for watch_start: interval_minutes must be an integer from 1 to 1440 (got string "abc"). Correct …“
    public static func invalidArguments(_ tool: String, _ problems: [Problem], hint: String? = nil) -> String {
        let name = ForeignText.line(tool, limit: 64)
        let shown = problems.prefix(maxProblems).map(\.text).joined(separator: "; ")
        let more = problems.count > maxProblems ? " (and \(problems.count - maxProblems) more)" : ""
        let next = hint ?? (problems.contains { if case .missing = $0.issue { true } else { false } }
            ? "Fill in the missing values (from another tool's result or by asking the user; do not invent them) and call \(name) again."
            : "Correct the arguments and call \(name) again.")
        return "Invalid arguments for \(name): \(shown)\(more). \(next)"
    }

    /// Die Argumente sind kein JSON-Objekt.
    public static func notAnObject(_ tool: String, got: JSONValue) -> String {
        invalidArguments(tool, [.type("arguments", "a JSON object", got: got)])
    }

    /// Unbekanntes Werkzeug; nennt ähnliche angebotene Namen (gleicher Name mit oder ohne Präfix, nur Groß/klein anders).
    public static func unknownTool(_ name: String, offered: [String]) -> String {
        let similar = Self.similar(name, in: offered)
        let guess = similar.isEmpty ? "" : " Did you mean \(similar.joined(separator: " or "))?"
        return "Unknown tool \"\(ForeignText.line(name, limit: 64))\".\(guess) Call only tools from the tool list of this request; do not retry this name."
    }

    /// `open` mit einem App-Namen, zu dem keine installierte App passt; nennt ähnliche (`AppNameMatch`).
    public static func appNotFound(_ name: String, suggestions: [String]) -> String {
        let shown = "No installed app is called \"\(ForeignText.line(name, limit: 64))\"."
        guard !suggestions.isEmpty else {
            return shown + " Open an http(s) address instead if the user meant a website, or ask the user; do not retry the same name."
        }
        let names = suggestions.prefix(3).map { ForeignText.line($0, limit: 64) }
        return shown + " Did you mean \(names.joined(separator: " or "))? Call open again with one of these names or ask the user; do not retry the same name."
    }

    /// `open` mit einem App-Namen, der auf mehrere Apps passt.
    public static func ambiguousApp(_ name: String, _ matches: [String]) -> String {
        "\"\(ForeignText.line(name, limit: 64))\" matches several apps: \(list(matches)). Ask the user which one, then call open with that exact name."
    }

    /// Ein Argument zeigt auf einen gesperrten Ort (`SecretPaths`): nichts ist passiert, kein neuer Versuch.
    public static func protectedPath(_ value: String) -> String {
        "\"\(ForeignText.line(value, limit: 120))\" points to a protected location (keys, passwords, tokens, browser data). "
            + "Nothing was done. Lotse never passes such paths to tools; do not retry with this or another path to it, tell the user."
    }

    /// Fehlerergebnis eines MCP-Servers: sein Text bleibt, dahinter ein kurzer allgemeiner Hinweis.
    public static func serverError(_ text: String) -> String {
        text.isEmpty ? serverHint : "\(text)\n\(serverHint)"
    }

    /// Lotses Hinweis hinter dem Fehlertext eines MCP-Servers (`ToolResult.note`, außerhalb des Rahmens).
    public static let serverHint = "[The tool reported an error. Fix wrong arguments, get missing values with another tool or ask the user; do not repeat the identical call.]"

    /// „ (got string "abc")“; nil: nichts angegeben.
    static func got(_ value: JSONValue?) -> String {
        guard let value else { return "" }
        return " (got \(shown(value)))"
    }

    static func shown(_ value: JSONValue) -> String {
        switch value {
        case .null: "null"
        case .bool(let b): "boolean \(b)"
        case .number(let n): "number \(n.rounded() == n && abs(n) < 1e15 ? String(Int64(n)) : String(n))"
        case .string(let s): "string \"\(ForeignText.line(s, limit: 40))\""
        case .array: "an array"
        case .object: "an object"
        }
    }

    static func list(_ values: [String]) -> String {
        let shown = values.prefix(20).map { ForeignText.line($0, limit: 40) }.joined(separator: ", ")
        return values.count > 20 ? shown + ", …" : shown
    }

    static func similar(_ name: String, in offered: [String]) -> [String] {
        let n = name.lowercased()
        guard !n.isEmpty else { return [] }
        let hits = offered.filter { o in
            let l = o.lowercased()
            return l != n && (l.hasSuffix("_" + n) || n.hasSuffix("_" + l) || l.replacingOccurrences(of: "-", with: "_") == n.replacingOccurrences(of: "-", with: "_"))
        }
        let exactCase = offered.filter { $0 != name && $0.lowercased() == n }
        return Array((exactCase + hits).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.prefix(3))
    }
}
