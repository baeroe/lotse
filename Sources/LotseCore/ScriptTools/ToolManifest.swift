import Foundation

/// Wie ein Skript-Tool vor dem Lauf fragt (Toolkit-Design, „Eigene Tools“; Regeln in `ApprovalPolicy`).
public enum ToolConfirm: String, Equatable, Sendable, CaseIterable {
    case ask, announce, never
}

/// Ein deklariertes Argument eines Skript-Tools. Das Modell befüllt nur diese; Lotse prüft Typ und Grenzen.
public struct ToolArgument: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case string, integer, number, boolean
        case enumeration([String])
        /// Pfad zu einer vorhandenen Datei (Freiheit-Design B3): Lotse prüft, dass es sie gibt, dass sie regulär ist und nicht
        /// auf der Sperrliste liegt, und gibt dem Skript den absoluten Pfad; die Rückfrage zeigt Name und Größe.
        case file

        public var title: String {
            switch self {
            case .string: L("Text")
            case .file: L("Datei")
            case .integer: L("ganze Zahl")
            case .number: L("Zahl")
            case .boolean: L("ja/nein")
            case .enumeration(let values): values.joined(separator: " | ")
            }
        }
    }

    public let name: String
    public let kind: Kind
    public let description: String
    public let required: Bool
    /// Gilt, wenn das Modell das Argument weglässt.
    public let defaultValue: JSONValue?
    public let minimum: Double?
    public let maximum: Double?

    public init(name: String, kind: Kind, description: String = "", required: Bool = false, defaultValue: JSONValue? = nil,
                minimum: Double? = nil, maximum: Double? = nil) {
        self.name = name; self.kind = kind; self.description = description; self.required = required
        self.defaultValue = defaultValue; self.minimum = minimum; self.maximum = maximum
    }

    /// `LOTSE_ARG_<NAME>`: Großbuchstaben, „-“ wird „_“.
    public var environmentName: String { "LOTSE_ARG_" + name.uppercased().replacingOccurrences(of: "-", with: "_") }
}

/// Kopf einer TOOL.md (Toolkit-Design, „Eigene Tools“): `name` (= Ordner), `description`, `args`, `confirm` (Standard ask),
/// `timeout` (Standard 30, höchstens 300 Sekunden), `run` (Standard run.sh), `readonly` (Standard false). Unbekannte Felder
/// machen das Tool ungültig (ein Tippfehler bei `confirm` soll auffallen, nicht still „ask“ bleiben).
public struct ToolManifest: Equatable, Sendable {
    public static let maxDescriptionLength = 1024
    public static let maxArgumentDescriptionLength = 512
    public static let maxArguments = 32
    public static let maxArgumentNameLength = 64
    public static let defaultTimeout = 30
    public static let maxTimeout = 300
    public static let defaultRun = "run.sh"
    static let knownFields: Set<String> = ["name", "description", "args", "confirm", "timeout", "run", "readonly"]
    static let argumentFields: Set<String> = ["type", "description", "required", "default", "minimum", "maximum", "values"]

    public let name: String
    public let description: String
    public let arguments: [ToolArgument]
    public let confirm: ToolConfirm
    public let timeout: Int
    public let run: String
    /// Nur für den späteren Schutz gegen erfundene Aktionen (Aufgabe 7), nie für Rückfragen.
    public let readonly: Bool

    public init(name: String, description: String, arguments: [ToolArgument] = [], confirm: ToolConfirm = .ask,
                timeout: Int = ToolManifest.defaultTimeout, run: String = ToolManifest.defaultRun, readonly: Bool = false) {
        self.name = name; self.description = description; self.arguments = arguments; self.confirm = confirm
        self.timeout = timeout; self.run = run; self.readonly = readonly
    }

    public struct Problem: Error, Equatable, Sendable {
        public let message: String
        public init(_ message: String) { self.message = message }
    }

    /// Kopf einer TOOL.md lesen und prüfen; `folder` ist der Ordnername (muss `name` sein).
    public static func parse(_ text: String, folder: String) throws(Problem) -> ToolManifest {
        let entries: [SkillFrontmatter.Entry]
        do { entries = try SkillFrontmatter.parseEntries(text).entries } catch { throw Problem(error.message) }
        var seen = Set<String>()
        for e in entries {
            guard knownFields.contains(e.key) else { throw Problem(L("Unbekanntes Feld „%@“ im Kopf", "\(shown(e.key))")) }
            guard seen.insert(e.key).inserted else { throw Problem(L("Feld „%@“ doppelt", "\(e.key)")) }
        }
        func field(_ key: String) -> String? {
            entries.first { $0.key == key }.map { SkillFrontmatter.scalar($0.value, $0.block) }
        }
        guard let name = field("name"), !name.isEmpty else { throw Problem(L("name fehlt im Kopf")) }
        guard name == folder else { throw Problem(L("name „%@“ passt nicht zum Ordnernamen", "\(shown(name))")) }
        let description = ChangeText.cleaned(field("description") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !description.isEmpty else { throw Problem(L("description fehlt im Kopf")) }
        guard description.count <= maxDescriptionLength else {
            throw Problem(L("description zu lang (%@ Zeichen, höchstens %@)", "\(description.count)", "\(maxDescriptionLength)"))
        }
        let confirm: ToolConfirm
        if let raw = field("confirm") {
            guard let c = ToolConfirm(rawValue: raw) else { throw Problem(L("confirm „%@“ unbekannt (ask, announce oder never)", shown(raw))) }
            confirm = c
        } else {
            confirm = .ask
        }
        var timeout = defaultTimeout
        if let raw = field("timeout") {
            guard let t = Int(raw), (1...maxTimeout).contains(t) else {
                throw Problem(L("timeout muss eine ganze Zahl von 1 bis %@ sein (Sekunden)", "\(maxTimeout)"))
            }
            timeout = t
        }
        let run = field("run") ?? defaultRun
        guard Self.validRunPath(run) else { throw Problem(L("run muss eine Datei im Tool-Ordner sein (kein „..“, nicht absolut)")) }
        var readonly = false
        if let raw = field("readonly") {
            guard let b = bool(raw) else { throw Problem(L("readonly muss true oder false sein")) }
            readonly = b
        }
        var arguments: [ToolArgument] = []
        if let args = entries.first(where: { $0.key == "args" }) {
            arguments = try parseArguments(value: args.value, block: args.block)
        }
        return ToolManifest(name: name, description: description, arguments: arguments, confirm: confirm, timeout: timeout,
                            run: run, readonly: readonly)
    }

    static func validRunPath(_ run: String) -> Bool {
        let parts = run.split(separator: "/", omittingEmptySubsequences: false)
        return !run.isEmpty && !run.hasPrefix("/") && !run.hasPrefix("~") && !run.contains("\0") && !parts.contains("..")
            && !parts.contains("") && !parts.contains(".")
    }

    // MARK: Argumente

    /// `args:` mit Inline-Abbildung (`{…}`) oder eingerücktem Block; je Argument eine Inline-Abbildung oder ein eingerückter
    /// Block mit `schlüssel: wert` (Listen inline `[a, b]` oder als `- a`-Zeilen). Alles andere ist ungültig.
    static func parseArguments(value: String, block: [String]) throws(Problem) -> [ToolArgument] {
        let pairs: [(String, MiniYAML.Value)]
        do throws(MiniYAML.Problem) {
            let inline = MiniYAML.stripComment(value)
            if !inline.isEmpty {
                guard block.allSatisfy({ MiniYAML.isBlank($0) }) else { throw MiniYAML.Problem(L("args: nach einer Inline-Abbildung keine eingerückten Zeilen")) }
                guard case .map(let p) = try MiniYAML.flow(inline) else { throw MiniYAML.Problem(L("args muss eine Abbildung sein (Name: {…})")) }
                pairs = p
            } else {
                pairs = try MiniYAML.blockMap(block, context: "args")
            }
        } catch {
            throw Problem(error.message)
        }
        guard pairs.count <= maxArguments else { throw Problem(L("Mehr als %@ Argumente", "\(maxArguments)")) }
        var out: [ToolArgument] = [], env = Set<String>()
        for (name, spec) in pairs {
            let arg = try argument(name, spec)
            guard env.insert(arg.environmentName).inserted else {
                throw Problem(L("Argumente „%@“ und ein anderes ergeben dieselbe Variable %@", name, "\(arg.environmentName)"))
            }
            out.append(arg)
        }
        return out
    }

    /// Kleinbuchstabe vorn, dann a-z, 0-9, „_“ und „-“.
    static func validArgumentName(_ s: String) -> Bool {
        guard (1...maxArgumentNameLength).contains(s.count), let first = s.unicodeScalars.first, ("a"..."z").contains(first) else { return false }
        return s.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "_" || $0 == "-" }
    }

    static func argument(_ name: String, _ spec: MiniYAML.Value) throws(Problem) -> ToolArgument {
        guard validArgumentName(name) else {
            throw Problem(L("Argumentname „%@“ ungültig: Kleinbuchstabe vorn, dann a-z, 0-9, _ und -", "\(shown(name))"))
        }
        guard case .map(let pairs) = spec else { throw Problem(L("Argument „%@“: erwartet {type: …, description: …}", name)) }
        var fields: [String: MiniYAML.Value] = [:]
        for (k, v) in pairs {
            guard argumentFields.contains(k) else { throw Problem(L("Argument „%@“: unbekannter Schlüssel „%@“", name, "\(shown(k))")) }
            guard fields.updateValue(v, forKey: k) == nil else { throw Problem(L("Argument „%@“: „%@“ doppelt", name, k)) }
        }
        func text(_ key: String) throws(Problem) -> String? {
            guard let v = fields[key] else { return nil }
            guard case .scalar(let s, _) = v else { throw Problem(L("Argument „%@“: %@ muss ein einzelner Wert sein", name, key)) }
            return s
        }
        func number(_ key: String) throws(Problem) -> Double? {
            guard let s = try text(key) else { return nil }
            guard let d = Double(s), d.isFinite else { throw Problem(L("Argument „%@“: %@ muss eine Zahl sein", name, key)) }
            return d
        }
        guard let type = try text("type") else { throw Problem(L("Argument „%@“: type fehlt", name)) }
        let kind: ToolArgument.Kind
        switch type {
        case "string": kind = .string
        case "integer": kind = .integer
        case "number": kind = .number
        case "boolean": kind = .boolean
        case "file": kind = .file
        case "enum":
            guard case .list(let items)? = fields["values"] else { throw Problem(L("Argument „%@“: enum braucht values: [a, b]", name)) }
            var values: [String] = []
            for item in items {
                guard case .scalar(let s, _) = item, !s.isEmpty else { throw Problem(L("Argument „%@“: values enthält einen leeren oder verschachtelten Wert", name)) }
                guard !values.contains(s) else { throw Problem(L("Argument „%@“: Wert „%@“ doppelt", name, "\(shown(s))")) }
                values.append(s)
            }
            guard !values.isEmpty else { throw Problem(L("Argument „%@“: values ist leer", name)) }
            kind = .enumeration(values)
        default:
            throw Problem(L("Argument „%@“: type „%@“ unbekannt (string, integer, number, boolean, enum, file)", name, "\(shown(type))"))
        }
        if fields["values"] != nil, type != "enum" { throw Problem(L("Argument „%@“: values gibt es nur bei type: enum", name)) }
        let description = ChangeText.cleaned(try text("description") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard description.count <= maxArgumentDescriptionLength else {
            throw Problem(L("Argument „%@“: description zu lang (höchstens %@ Zeichen)", name, "\(maxArgumentDescriptionLength)"))
        }
        var required = false
        if let raw = try text("required") {
            guard let b = bool(raw) else { throw Problem(L("Argument „%@“: required muss true oder false sein", name)) }
            required = b
        }
        let minimum = try number("minimum"), maximum = try number("maximum")
        if minimum != nil || maximum != nil {
            guard kind == .integer || kind == .number else { throw Problem(L("Argument „%@“: minimum/maximum nur bei integer oder number", name)) }
            if kind == .integer, [minimum, maximum].contains(where: { $0.map { $0 != $0.rounded() } ?? false }) {
                throw Problem(L("Argument „%@“: minimum/maximum müssen ganze Zahlen sein", name))
            }
            if let lo = minimum, let hi = maximum, lo > hi { throw Problem(L("Argument „%@“: minimum größer als maximum", name)) }
        }
        var defaultValue: JSONValue?
        if let v = fields["default"] {
            guard case .scalar(let raw, let quoted) = v else { throw Problem(L("Argument „%@“: default muss ein einzelner Wert sein", name)) }
            let candidate: JSONValue?
            switch kind {
            case .string, .file: candidate = .string(raw)
            case .integer: candidate = quoted ? nil : Int(raw).map { .number(Double($0)) }
            case .number: candidate = quoted ? nil : Double(raw).flatMap { $0.isFinite ? .number($0) : nil }
            case .boolean: candidate = quoted ? nil : bool(raw).map(JSONValue.bool)
            case .enumeration: candidate = .string(raw)
            }
            let arg = ToolArgument(name: name, kind: kind, minimum: minimum, maximum: maximum)
            guard let candidate, arg.check(candidate) == nil else {
                throw Problem(minimum != nil || maximum != nil
                    ? L("Argument „%@“: default „%@“ passt nicht zu type %@ und den Grenzen", name, shown(raw), type)
                    : L("Argument „%@“: default „%@“ passt nicht zu type %@", name, shown(raw), type))
            }
            if required { throw Problem(L("Argument „%@“: required und default zusammen ergeben keinen Sinn", name)) }
            defaultValue = candidate
        }
        return ToolArgument(name: name, kind: kind, description: description, required: required, defaultValue: defaultValue,
                            minimum: minimum, maximum: maximum)
    }

    static func bool(_ s: String) -> Bool? { s == "true" ? true : s == "false" ? false : nil }
    static func shown(_ s: String) -> String { ChangeText.visible(String(s.prefix(64))) }

    // MARK: Schema

    /// JSON-Schema fürs Modell: je Argument Typ, Beschreibung, Grenzen, Werte und Standard; keine weiteren Eigenschaften.
    public var schema: JSONValue {
        var properties: [String: JSONValue] = [:]
        for a in arguments {
            var p: [String: JSONValue] = [:]
            switch a.kind {
            case .string: p["type"] = .string("string")
            case .file: p["type"] = .string("string")
            case .integer: p["type"] = .string("integer")
            case .number: p["type"] = .string("number")
            case .boolean: p["type"] = .string("boolean")
            case .enumeration(let values):
                p["type"] = .string("string")
                p["enum"] = .array(values.map(JSONValue.string))
            }
            if a.kind == .file {
                p["description"] = .string((a.description.isEmpty ? "" : a.description + " ") + "Path to an existing file (absolute or ~/…).")
            } else if !a.description.isEmpty { p["description"] = .string(a.description) }
            if let m = a.minimum { p["minimum"] = .number(m) }
            if let m = a.maximum { p["maximum"] = .number(m) }
            if let d = a.defaultValue { p["default"] = d }
            properties[a.name] = .object(p)
        }
        return .object([
            "type": .string("object"),
            "properties": .object(properties),
            "required": .array(arguments.filter(\.required).map { .string($0.name) }),
            "additionalProperties": .bool(false),
        ])
    }
}

// MARK: Argumente prüfen

/// Ein geprüfter Wert, wie ihn das Skript bekommt.
public struct ResolvedArgument: Equatable, Sendable {
    public let argument: ToolArgument
    /// Text für argv und Umgebung (Zahlen ohne Gebietsschema, ganze Zahlen ohne Nachkommastellen).
    public let text: String
    /// Nur bei boolean.
    public let flag: Bool?
}

extension ToolArgument {
    /// Höchstlänge eines Textwerts (Zeichen).
    public static let maxTextLength = 4096

    /// nil, wenn `value` passt; sonst das Problem (für das Modell, `ToolError`).
    func check(_ value: JSONValue) -> ToolError.Problem? {
        switch kind {
        case .string, .file:
            guard let s = value.stringValue else { return .type(name, kind == .file ? "a file path" : "text", got: value) }
            return Self.textProblem(s).map { .other(name, $0) }
        case .enumeration(let values):
            guard let s = value.stringValue, values.contains(s) else { return .notAllowed(name, values, got: value) }
            return nil
        case .boolean:
            return value.boolValue == nil ? .type(name, "true or false", got: value) : nil
        case .integer, .number:
            let what = kind == .integer ? "an integer" : "a number"
            let bounds = switch (minimum, maximum) {
            case let (lo?, hi?): "\(what) from \(Self.format(lo)) to \(Self.format(hi))"
            case let (lo?, nil): "\(what) of at least \(Self.format(lo))"
            case let (nil, hi?): "\(what) of at most \(Self.format(hi))"
            case (nil, nil): what
            }
            guard case .number(let d) = value, d.isFinite else { return .type(name, bounds, got: value) }
            if kind == .integer, d != d.rounded() || abs(d) > 9_007_199_254_740_992 { return .type(name, bounds, got: value) }
            if let lo = minimum, d < lo { return .range(name, bounds, got: value) }
            if let hi = maximum, d > hi { return .range(name, bounds, got: value) }
            return nil
        }
    }

    static func textProblem(_ s: String) -> String? {
        if s.contains("\0") { return "contains a null character" }
        if s.count > maxTextLength { return "is too long (at most \(maxTextLength) characters)" }
        return nil
    }

    static func format(_ d: Double) -> String {
        if d == d.rounded(), abs(d) < 1e15 { return String(Int64(d)) }
        return String(d)
    }

    func resolved(_ value: JSONValue) -> ResolvedArgument {
        switch value {
        case .bool(let b): ResolvedArgument(argument: self, text: b ? "true" : "false", flag: b)
        case .number(let d): ResolvedArgument(argument: self, text: Self.format(d), flag: nil)
        default: ResolvedArgument(argument: self, text: value.stringValue ?? "", flag: nil)
        }
    }
}

extension ToolManifest {
    /// Argumente des Modells prüfen: ein Objekt (oder nichts), nur deklarierte Namen, Pflicht vorhanden, Typ und Grenzen;
    /// fehlende mit `default` bekommen ihn, `null` gilt als weggelassen. Reihenfolge wie in TOOL.md. Fehler als Text fürs Modell.
    /// `tool`: Name im Modell (bei Kollision `tool_<name>`), sonst `name`.
    public func resolve(_ arguments: JSONValue, as tool: String? = nil) -> Result<[ResolvedArgument], ScriptToolFailure> {
        let toolName = tool ?? name
        let given: [String: JSONValue]
        switch arguments {
        case .null: given = [:]
        case .object(let o): given = o
        default: return .failure(ScriptToolFailure(ToolError.notAnObject(toolName, got: arguments)))
        }
        let known = Set(self.arguments.map(\.name))
        let allowed = self.arguments.map(\.name)
        var problems = given.keys.filter { !known.contains($0) }.sorted().map { ToolError.Problem.unknown($0, allowed: allowed) }
        var out: [ResolvedArgument] = []
        for a in self.arguments {
            let value = given[a.name].flatMap { $0 == .null ? nil : $0 } ?? a.defaultValue
            guard let value else {
                if a.required { problems.append(.missing(a.name, a.description.isEmpty ? nil : ForeignText.line(a.description, limit: 120))) }
                continue
            }
            if let problem = a.check(value) { problems.append(problem); continue }
            out.append(a.resolved(value))
        }
        guard problems.isEmpty else { return .failure(ScriptToolFailure(ToolError.invalidArguments(toolName, problems))) }
        return .success(out)
    }
}

/// Grund, warum ein Skript-Tool nicht läuft; geht als Fehlertext an das Modell.
public struct ScriptToolFailure: Error, Equatable, Sendable {
    /// Für Nutzer (Reiter, Rückfrage), lokalisiert oder schon englisch.
    public let message: String
    /// Für das Modell (Werkzeugergebnis), immer englisch; ohne eigenen Text die `message`.
    public let modelText: String
    public init(_ message: String, model: String? = nil) {
        self.message = message
        modelText = model ?? message
    }
}

// MARK: Kleines YAML

/// Die kleine, strikte YAML-Teilmenge für `args`: Inline-Abbildungen `{a: 1, b: [x, y]}`, Inline-Listen, Zeichenketten in
/// `"…"`/`'…'`, eingerückte Blöcke `schlüssel: wert` und `- eintrag`. Keine Anker, Tags, Blockwerte (`|`, `>`), keine
/// mehrzeiligen einfachen Werte. In Inline-Abbildungen beenden `,`, `}` und `]` einen einfachen Wert (wie in YAML): Kommas
/// in Beschreibungen gehören in Anführungszeichen.
enum MiniYAML {
    indirect enum Value {
        /// `quoted`: in Anführungszeichen (dann nie Zahl oder Wahrheitswert).
        case scalar(String, quoted: Bool)
        case list([Value])
        case map([(String, Value)])
    }

    struct Problem: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    static func isBlank(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.isEmpty || t.hasPrefix("#")
    }

    static func indent(_ line: String) throws(Problem) -> Int {
        let lead = line.prefix { $0 == " " || $0 == "\t" }
        if lead.contains("\t") { throw Problem(L("Tabulator zur Einrückung (nur Leerzeichen)")) }
        return lead.count
    }

    /// Kommentar ab „ #“ außerhalb von Anführungszeichen entfernen, Ränder trimmen.
    static func stripComment(_ s: String) -> String {
        var quote: Character?
        var previous: Character = " "
        for (i, c) in zip(s.indices, s) {
            if let q = quote {
                if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == "#", previous == " " || previous == "\t" {
                return String(s[..<i]).trimmingCharacters(in: .whitespaces)
            }
            previous = c
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// Eingerückter Block aus `schlüssel: wert`-Zeilen gleicher Einrückung; ein leerer Wert nimmt die tiefer eingerückten
    /// Zeilen darunter als Abbildung oder (`- …`) Liste.
    static func blockMap(_ lines: [String], context: String) throws(Problem) -> [(String, Value)] {
        let content = lines.filter { !isBlank($0) }
        guard let first = content.first else { return [] }
        let base = try indent(first)
        var out: [(String, Value)] = []
        var i = 0
        while i < content.count {
            let line = content[i]
            let n = try indent(line)
            guard n == base else { throw Problem(L("%@: Einrückung passt nicht („%@“)", context, "\(shown(line))")) }
            let (key, rest) = try keyValue(line, context: context)
            i += 1
            var child: [String] = []
            while i < content.count, try indent(content[i]) > base {
                child.append(content[i])
                i += 1
            }
            if let c = rest.first, c == "|" || c == ">" {
                throw Problem(L("%@ → %@: Blockwerte (| und >) gibt es hier nicht; Text in eine Zeile, notfalls in Anführungszeichen", context, key))
            }
            if !rest.isEmpty {
                guard child.isEmpty else { throw Problem(L("%@ → %@: Wert und eingerückte Zeilen zugleich", context, key)) }
                out.append((key, try flow(rest)))
            } else if child.isEmpty {
                throw Problem(L("%@ → %@: Wert fehlt", context, key))
            } else if child.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).hasPrefix("- ") || $0.trimmingCharacters(in: .whitespaces) == "-" }) {
                out.append((key, try blockList(child, context: "\(context) → \(key)")))
            } else {
                out.append((key, .map(try blockMap(child, context: "\(context) → \(key)"))))
            }
            guard !out.dropLast().contains(where: { $0.0 == key }) else { throw Problem(L("%@: „%@“ doppelt", context, key)) }
        }
        return out
    }

    static func blockList(_ lines: [String], context: String) throws(Problem) -> Value {
        let base = try indent(lines[0])
        var items: [Value] = []
        for line in lines {
            guard try indent(line) == base else { throw Problem(L("%@: Einrückung der Liste passt nicht", context)) }
            let item = stripComment(String(line.trimmingCharacters(in: .whitespaces).dropFirst()))
            guard !item.isEmpty else { throw Problem(L("%@: leerer Listeneintrag", context)) }
            let v = try flow(item)
            if case .map = v { throw Problem(L("%@: verschachtelte Abbildung in der Liste", context)) }
            items.append(v)
        }
        return .list(items)
    }

    static func keyValue(_ line: String, context: String) throws(Problem) -> (String, String) {
        let text = stripComment(line)
        var p = Parser(text)
        let key = try p.key()
        guard p.eat(":") else { throw Problem(L("%@: „:“ fehlt in „%@“", context, "\(shown(text))")) }
        guard p.atEnd || p.peek == " " else { throw Problem(L("%@: nach „%@:“ fehlt ein Leerzeichen", context, key)) }
        return (key, String(p.rest).trimmingCharacters(in: .whitespaces))
    }

    /// Ein ganzer Inline-Wert (Abbildung, Liste, Zeichenkette oder einfacher Wert).
    static func flow(_ text: String) throws(Problem) -> Value {
        var p = Parser(text)
        let v = try p.value(top: true)
        p.skipSpaces()
        guard p.atEnd else { throw Problem(L("Unerwartetes „%@“ nach einem Wert", "\(shown(String(p.rest)))")) }
        return v
    }

    static func shown(_ s: String) -> String { ChangeText.visible(String(s.prefix(60))) }

    struct Parser {
        let chars: [Character]
        var i = 0
        init(_ s: String) { chars = Array(s) }

        var atEnd: Bool { i >= chars.count }
        var peek: Character? { atEnd ? nil : chars[i] }
        var rest: Substring { Substring(String(chars[min(i, chars.count)...])) }

        mutating func skipSpaces() { while let c = peek, c == " " || c == "\t" { i += 1 } }
        mutating func eat(_ c: Character) -> Bool {
            skipSpaces()
            guard peek == c else { return false }
            i += 1
            return true
        }

        mutating func key() throws(Problem) -> String {
            skipSpaces()
            if let c = peek, c == "\"" || c == "'" { return try quoted() }
            var out = ""
            while let c = peek, c != ":", c != ",", c != "}", c != "{", c != "[", c != "]" { out.append(c); i += 1 }
            let key = out.trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { throw Problem(L("Schlüssel fehlt")) }
            return key
        }

        /// `top`: ganzer Wert einer Zeile; dort darf ein einfacher Wert auch Kommas und Klammern enthalten.
        mutating func value(top: Bool = false) throws(Problem) -> Value {
            skipSpaces()
            switch peek {
            case "{"?: return try map()
            case "["?: return try list()
            case "\""?, "'"?: return .scalar(try quoted(), quoted: true)
            default:
                var out = ""
                while let c = peek, top || (c != "," && c != "}" && c != "]") {
                    if !top, c == "{" || c == "[" { throw Problem(L("Klammer mitten in einem Wert; Text mit , { } [ ] in Anführungszeichen setzen")) }
                    out.append(c); i += 1
                }
                let s = out.trimmingCharacters(in: .whitespaces)
                if s.hasPrefix("&") || s.hasPrefix("*") || s.hasPrefix("!") || s == "|" || s == ">" || s.hasPrefix("|") || s.hasPrefix(">") {
                    throw Problem(L("„%@“: Anker, Tags und Blockwerte gibt es hier nicht", "\(MiniYAML.shown(s))"))
                }
                return .scalar(s, quoted: false)
            }
        }

        mutating func map() throws(Problem) -> Value {
            i += 1 // {
            var out: [(String, Value)] = []
            if eat("}") { return .map(out) }
            while true {
                let k = try key()
                guard eat(":") else { throw Problem(L("„:“ fehlt nach „%@“ (Kommas in Werten in Anführungszeichen setzen)", "\(MiniYAML.shown(k))")) }
                let v = try value()
                guard !out.contains(where: { $0.0 == k }) else { throw Problem(L("„%@“ doppelt", "\(MiniYAML.shown(k))")) }
                out.append((k, v))
                if eat(",") { continue }
                if eat("}") { return .map(out) }
                throw Problem(L("„}“ fehlt"))
            }
        }

        mutating func list() throws(Problem) -> Value {
            i += 1 // [
            var out: [Value] = []
            if eat("]") { return .list(out) }
            while true {
                let v = try value()
                if case .map = v { throw Problem(L("verschachtelte Abbildung in einer Liste")) }
                if case .list = v { throw Problem(L("verschachtelte Liste")) }
                out.append(v)
                if eat(",") { continue }
                if eat("]") { return .list(out) }
                throw Problem(L("„]“ fehlt"))
            }
        }

        /// `"…"` mit `\"`, `\\`, `\n`, `\t`; `'…'` mit `''` für ein `'`.
        mutating func quoted() throws(Problem) -> String {
            let q = chars[i]
            i += 1
            var out = ""
            while let c = peek {
                i += 1
                if c == q {
                    if q == "'", peek == "'" { out.append("'"); i += 1; continue }
                    return out
                }
                if q == "\"", c == "\\", let e = peek {
                    i += 1
                    switch e {
                    case "n": out.append("\n")
                    case "t": out.append("\t")
                    case "\"", "\\", "/": out.append(e)
                    default: throw Problem(L("Unbekanntes Escape \\%@", "\(e)"))
                    }
                    continue
                }
                out.append(c)
            }
            throw Problem(L("Anführungszeichen nicht geschlossen"))
        }
    }
}
