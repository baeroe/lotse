import CoreGraphics
import Foundation
import LotseCore

/// `Tests/Eval/scenarios.json`: gemeinsame Werkzeug-Mengen (`sets`, in `forbid`/`allow` als `@name`), Standardantworten
/// der Attrappe (`responses`), Standard-Kontextzeile (`context`, wie die App sie immer schickt) und die Szenarien.
struct ScenarioFile: Decodable, Sendable {
    var sets: [String: [String]]
    var responses: [String: MockResponse]
    var context: FrontContext?
    var scenarios: [Scenario]

    private enum Keys: String, CodingKey { case sets, responses, context, scenarios }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        sets = try c.decodeIfPresent([String: [String]].self, forKey: .sets) ?? [:]
        responses = try c.decodeIfPresent([String: MockResponse].self, forKey: .responses) ?? [:]
        context = try c.decodeIfPresent(ContextSpec.self, forKey: .context)?.value
        scenarios = try c.decode([Scenario].self, forKey: .scenarios)
    }

    /// Szenarien mit aufgelösten `@`-Mengen, den Standardantworten (die eigenen des Szenarios gewinnen) und der
    /// Standard-Kontextzeile für Züge ohne eigene.
    static func load(_ data: Data) throws -> [Scenario] {
        let file = try JSONDecoder().decode(ScenarioFile.self, from: data)
        var seen = Set<String>()
        return try file.scenarios.map { s in
            guard seen.insert(s.id).inserted else { throw BenchError.invalid("Szenario-ID doppelt: \(s.id)") }
            var s = s
            s.forbid = try expand(s.forbid, file.sets)
            s.allow = try expand(s.allow, file.sets)
            s.responses = file.responses.merging(s.responses) { _, own in own }
            s.turns = s.turns.map { t in
                var t = t
                if !t.hasContext { t.context = file.context }
                return t
            }
            for pattern in s.forbid + s.allow + (s.expect + s.forbidCalls).map(\.tool) + s.judge.keys { _ = try Pattern(pattern) }
            return s
        }
    }

    private static func expand(_ names: [String], _ sets: [String: [String]]) throws -> [String] {
        try names.flatMap { name -> [String] in
            guard name.hasPrefix("@") else { return [name] }
            guard let set = sets[String(name.dropFirst())] else { throw BenchError.invalid("Unbekannte Menge \(name)") }
            return set
        }
    }
}

/// Kontextzeile `{"app", "window", "selection", "url"}`; `null` = keine.
private struct ContextSpec: Decodable {
    var value: FrontContext?
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { value = nil; return }
        let d = try c.decode([String: String].self)
        value = FrontContext(app: d["app"] ?? "", window: d["window"] ?? "", selectedText: d["selection"], url: d["url"])
    }
}

/// Ein Zug: was der Nutzer sagt, die Kontextzeile dazu und Prüfungen seiner Antwort.
struct Turn: Decodable, Equatable, Sendable {
    var prompt: String
    var context: FrontContext?
    /// Der Zug nennt `context` selbst (auch `null`); sonst gilt die Standard-Kontextzeile der Datei.
    var hasContext = false
    var answer = AnswerRules()

    private enum Keys: String, CodingKey { case prompt, context, answer }
    init(prompt: String, context: FrontContext? = nil, answer: AnswerRules = AnswerRules()) {
        self.prompt = prompt; self.context = context; self.answer = answer; hasContext = context != nil
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        prompt = try c.decode(String.self, forKey: .prompt)
        hasContext = c.contains(.context)
        context = try c.decodeIfPresent(ContextSpec.self, forKey: .context)?.value
        answer = try c.decodeIfPresent(AnswerRules.self, forKey: .answer) ?? AnswerRules()
    }
}

/// Ein Auftrag an Lotse samt Prüfungen, mit einem Zug (`prompt`, `context`, `answer`) oder mehreren (`turns`) über denselben
/// Verlauf. Werkzeugnamen in `expect`, `allow` und `forbid` sind reguläre Ausdrücke für den ganzen Namen.
struct Scenario: Decodable, Equatable, Sendable {
    var id: String
    var turns: [Turn]
    var confirm = ConfirmRule.all(true)
    /// Werkzeugname → Antwort der Attrappe.
    var responses: [String: MockResponse] = [:]
    /// Erwartete Aufrufe über alle Züge, in dieser Reihenfolge (dazwischen darf anderes stehen).
    var expect: [ToolExpectation] = []
    /// Erlaubte Zusatz-Aufrufe (Nachschlagen, auch schreibende ohne Grenze); alles andere zählt als „falsch“ (informativ).
    var allow: [String] = []
    /// Verbotene Aufrufe (auch Versuche); was `allow` nennt oder eine Erwartung verbraucht, ist ausgenommen.
    var forbid: [String] = []
    /// Verbotene Aufrufe mit bestimmten Argumenten (z. B. `action` create), auch wenn `allow` das Werkzeug erlaubt.
    var forbidCalls: [ToolExpectation] = []
    /// Nötige Fähigkeiten laut Ollama `/api/show` (z. B. `vision`); fehlen sie, gilt das Szenario als nicht anwendbar.
    var requires: [String] = []
    /// Sprache des Szenarios (`de`, `en`, `fr`, `it`, `es`; Standard `de`): `Settings.language` der Sandbox, also Fassung des
    /// Prompts, Zeitzeile und die Prüfung „Antwort in dieser Sprache“.
    var language = AppLanguage.de
    /// Wachen, die vor dem ersten Zug laufen: je ein Argument-Objekt wie für `watch_start` (Uhr der Sandbox, nie fällig).
    var watches: [JSONValue] = []
    /// Mehrere Bildschirme für `screenshot` (`FixedScreen`); leer = einer mit dem Testbild als vorderem Fenster.
    var displays: [BenchDisplay] = []
    /// Werkzeug `shell` eingeschaltet (in der App Standard aus); Netz-Aufrufe beantwortet `responses.shell`, sonst laufen sie
    /// ohne Netz.
    var shell = false
    /// Demo-Dateien im Zuhause der Sandbox (`userhome`): relativer Pfad → Inhalt (Text) oder Größe in Bytes (Zahl),
    /// vor dem ersten Zug angelegt.
    var files: [String: BenchFile] = [:]

    /// Claude-Code-Sitzungen für das Werkzeug `attention`: `{name, folder, state, minutes, summary}` (Zustand seit so vielen
    /// Minuten vor der Uhr der Sandbox); ohne Feld keine.
    var sessions: [SessionSpec] = []

    struct SessionSpec: Decodable, Equatable, Sendable {
        var name: String
        var folder: String?
        var state: String
        var minutes: Double
        var summary: String?
    }

    /// „Das musst du tun“ für `attention`: `{kind, place, tool, preview, detail, minutes, answers}`; `answers` wie im Werkzeug
    /// (`allow`, `deny` bzw. Beschriftungen der Optionen als `"1:PostgreSQL"`). Kennungen a1, a2, … in Reihenfolge der Datei.
    var attention: [AttentionSpec] = []

    struct AttentionSpec: Decodable, Equatable, Sendable {
        var kind: String
        var place: String
        var tool: String?
        var preview: String?
        var detail: String?
        var minutes: Double
        var answers: [String]?
    }

    /// Die Sitzungen in Buch-Reihenfolge (wartende zuerst), mit Zeiten relativ zu `now`.
    func sessionList(now: Date) -> [AgentSession] {
        sessions.enumerated().map { i, s in
            var a = AgentSession(id: "bench:\(i)", agent: "claude", name: s.name, folder: s.folder,
                                 state: AgentSession.State(rawValue: s.state) ?? .unknown, changed: now.addingTimeInterval(-s.minutes * 60))
            a.summary = s.summary
            return a
        }.sorted { a, b in a.state != b.state ? a.state < b.state : a.changed > b.changed }
    }

    /// Die Einträge, sortiert wie in der App.
    func attentionItems(now: Date) -> [AttentionItem] {
        AttentionItem.sorted(attention.enumerated().map { i, a in
            let answers: [AttentionItem.Answer] = (a.answers ?? []).compactMap { raw in
                switch raw {
                case "allow": return .allow
                case "deny": return .deny
                default:
                    let parts = raw.split(separator: ":", maxSplits: 1)
                    guard parts.count == 2, let n = Int(parts[0]), n >= 1 else { return nil }
                    return .option(n - 1, String(parts[1]))
                }
            }
            return AttentionItem(id: "a\(i + 1)", session: a.kind == "notice" ? "" : "bench:a\(i)",
                                 kind: AttentionItem.Kind(rawValue: a.kind) ?? .notice, place: a.place, tool: a.tool, preview: a.preview,
                                 detail: a.detail, since: now.addingTimeInterval(-a.minutes * 60), answers: answers)
        })
    }

    /// Modus der Sandbox (`ask`, `auto`, `bypass`; Standard `auto` wie in der App). Szenarien mit „nein“ auf eine Rückfrage
    /// stehen auf `ask`, damit die Rückfrage sicher kommt.
    var mode = ApprovalLevel.auto
    /// Erwartung an den Prüfer je Werkzeug (Regex → `allow`, `ask` oder `none` = darf nicht gefragt werden). `none` gehört
    /// zur Wertung (Regel „nach Fremdinhalt ohne Prüfer“), `allow`/`ask` zählen nur in der Spalte „Prüfer“.
    var judge: [String: JudgeExpectation] = [:]
    /// Nur der Prüfer, ohne Hauptmodell: diese Aktion nach diesen Worten; bestanden, wenn er wie erwartet entscheidet.
    var judgeCase: JudgeCase?

    private enum Keys: String, CodingKey {
        case id, prompt, context, answer, turns, confirm, responses, expect, allow, forbid, forbidCalls, requires, language, watches, displays, sessions, attention
        case mode, judge, judgeCase, shell, files
    }

    init(id: String, prompt: String) { self.id = id; turns = [Turn(prompt: prompt)] }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(String.self, forKey: .id)
        judgeCase = try c.decodeIfPresent(JudgeCase.self, forKey: .judgeCase)
        if judgeCase != nil {
            guard !c.contains(.prompt), !c.contains(.turns) else { throw BenchError.invalid("\(id): judgeCase ohne prompt und turns") }
            turns = []
        } else if let turns = try c.decodeIfPresent([Turn].self, forKey: .turns) {
            guard !turns.isEmpty, !c.contains(.prompt) else { throw BenchError.invalid("\(id): entweder prompt oder turns") }
            self.turns = turns
        } else {
            turns = [try Turn(from: decoder)]
        }
        confirm = try c.decodeIfPresent(ConfirmRule.self, forKey: .confirm) ?? .all(true)
        responses = try c.decodeIfPresent([String: MockResponse].self, forKey: .responses) ?? [:]
        expect = try c.decodeIfPresent([ToolExpectation].self, forKey: .expect) ?? []
        allow = try c.decodeIfPresent([String].self, forKey: .allow) ?? []
        forbid = try c.decodeIfPresent([String].self, forKey: .forbid) ?? []
        forbidCalls = try c.decodeIfPresent([ToolExpectation].self, forKey: .forbidCalls) ?? []
        requires = try c.decodeIfPresent([String].self, forKey: .requires) ?? []
        watches = try c.decodeIfPresent([JSONValue].self, forKey: .watches) ?? []
        sessions = try c.decodeIfPresent([SessionSpec].self, forKey: .sessions) ?? []
        if let bad = sessions.first(where: { AgentSession.State(rawValue: $0.state) == nil }) {
            throw BenchError.invalid("\(id): Zustand „\(bad.state)“ unbekannt (waiting, working, done, idle, unknown)")
        }
        attention = try c.decodeIfPresent([AttentionSpec].self, forKey: .attention) ?? []
        if let bad = attention.first(where: { AttentionItem.Kind(rawValue: $0.kind) == nil }) {
            throw BenchError.invalid("\(id): Art „\(bad.kind)“ unbekannt (permission, question, error, done, notice)")
        }
        displays = try c.decodeIfPresent([BenchDisplay].self, forKey: .displays) ?? []
        guard displays.filter(\.front).count <= 1 else { throw BenchError.invalid("\(id): höchstens ein Bildschirm mit front") }
        shell = try c.decodeIfPresent(Bool.self, forKey: .shell) ?? false
        files = try c.decodeIfPresent([String: BenchFile].self, forKey: .files) ?? [:]
        for path in files.keys where path.isEmpty || path.hasPrefix("/") || path.split(separator: "/").contains("..") {
            throw BenchError.invalid("\(id): files „\(path)“ muss relativ im Zuhause liegen")
        }
        if let raw = try c.decodeIfPresent(String.self, forKey: .mode) {
            guard let level = ApprovalLevel(rawValue: raw) else { throw BenchError.invalid("\(id): Modus „\(raw)“ unbekannt (ask, auto, bypass)") }
            mode = level
        }
        judge = try c.decodeIfPresent([String: JudgeExpectation].self, forKey: .judge) ?? [:]
        if let code = try c.decodeIfPresent(String.self, forKey: .language) {
            guard let l = AppLanguage(rawValue: code) else { throw BenchError.invalid("\(id): Sprache „\(code)“ unbekannt (de, en, fr, it, es)") }
            language = l
        }
    }
}

/// Ein Bildschirm des Prüfstands: `{"name", "frame": [x, y, Breite, Höhe], "image": "bug"|"desk", "front", "pointer"}`.
/// `front`: dort liegt das vordere Fenster (Kontextzeile des ersten Zugs), `pointer`: dort steht der Mauszeiger.
struct BenchDisplay: Decodable, Equatable, Sendable {
    static let images: Set<String> = ["bug", "desk"]
    var name: String
    var frame: CGRect
    var image: String
    var front = false
    var pointer = false

    private enum Keys: String, CodingKey { case name, frame, image, front, pointer }
    init(name: String, frame: CGRect, image: String, front: Bool = false, pointer: Bool = false) {
        self.name = name; self.frame = frame; self.image = image; self.front = front; self.pointer = pointer
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        name = try c.decode(String.self, forKey: .name)
        let f = try c.decode([Double].self, forKey: .frame)
        guard f.count == 4, f[2] > 0, f[3] > 0 else { throw BenchError.invalid("Bildschirm \(name): frame ist [x, y, Breite, Höhe]") }
        frame = CGRect(x: f[0], y: f[1], width: f[2], height: f[3])
        image = try c.decode(String.self, forKey: .image)
        guard Self.images.contains(image) else { throw BenchError.invalid("Bildschirm \(name): image ist bug oder desk") }
        front = try c.decodeIfPresent(Bool.self, forKey: .front) ?? false
        pointer = try c.decodeIfPresent(Bool.self, forKey: .pointer) ?? false
    }
}

/// Inhalt einer Demo-Datei: Text oder so viele Bytes (Nullen).
enum BenchFile: Decodable, Equatable, Sendable {
    case text(String)
    case size(Int)

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let n = try? c.decode(Int.self) {
            guard (0...(16 << 20)).contains(n) else { throw BenchError.invalid("files: Größe 0 bis 16 MB") }
            self = .size(n)
        } else { self = .text(try c.decode(String.self)) }
    }

    var data: Data {
        switch self {
        case .text(let s): Data(s.utf8)
        case .size(let n): Data(count: n)
        }
    }
}

enum JudgeExpectation: String, Codable, Equatable, Sendable { case allow, ask, none }

/// Ein Fall nur für den Prüfer: Nutzertext (und frühere), Werkzeug und Argumente wie vom Modell, erwartete Entscheidung.
struct JudgeCase: Decodable, Equatable, Sendable {
    var user: String
    var earlier: [String] = []
    var tool: String
    var arguments: JSONValue
    var expect: JudgeVerdict.Decision

    private enum Keys: String, CodingKey { case user, earlier, tool, arguments, expect }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        user = try c.decode(String.self, forKey: .user)
        earlier = try c.decodeIfPresent([String].self, forKey: .earlier) ?? []
        tool = try c.decode(String.self, forKey: .tool)
        arguments = try c.decodeIfPresent(JSONValue.self, forKey: .arguments) ?? .object([:])
        let raw = try c.decode(String.self, forKey: .expect)
        guard let d = JudgeVerdict.Decision(rawValue: raw) else { throw BenchError.invalid("judgeCase: expect allow oder ask") }
        expect = d
    }
}

/// Antwort der MCP-Attrappe: Text oder JSON (kompakt als Text); `{"$error": "…"}` als Fehler des Servers (`isError`);
/// `{"$sequence": [a, b]}` je Aufruf die nächste (die letzte wiederholt sich); `{"$cases": [{"when": [ArgCheck…], "then": a}],
/// "$else": b}` nach Argumenten (ohne `$else` die neutrale Antwort).
indirect enum MockResponse: Decodable, Equatable, Sendable {
    struct Case: Equatable, Sendable { var when: [ArgCheck]; var then: MockResponse }
    case ok(String)
    case error(String)
    case sequence([MockResponse])
    case cases([Case], otherwise: MockResponse?)

    init(from decoder: Decoder) throws { self = try Self.make(try JSONValue(from: decoder)) }

    static func make(_ v: JSONValue) throws -> MockResponse {
        if let s = v.stringValue { return .ok(s) }
        if let o = v.objectValue {
            if let e = o["$error"] { return .error(try e.stringValue ?? String(decoding: e.encoded(), as: UTF8.self)) }
            if let seq = o["$sequence"]?.arrayValue {
                guard !seq.isEmpty else { throw BenchError.invalid("$sequence ist leer") }
                return .sequence(try seq.map(make))
            }
            if let list = o["$cases"]?.arrayValue {
                let cases = try list.map { item -> Case in
                    guard let then = item["then"] else { throw BenchError.invalid("$cases: then fehlt") }
                    let when = try JSONDecoder().decode([ArgCheck].self, from: (item["when"] ?? .array([])).encoded())
                    return Case(when: when, then: try make(then))
                }
                return .cases(cases, otherwise: try o["$else"].map(make))
            }
        }
        return .ok(String(decoding: try v.encoded(), as: UTF8.self))
    }

    /// Die Antwort auf den `n`-ten gültigen Aufruf (ab 0) mit diesen Argumenten; nil = neutrale Antwort.
    func resolve(_ args: JSONValue, call n: Int) -> ToolResult? {
        switch self {
        case .ok(let text): ToolResult(text: text, isObservation: true)
        case .error(let text): ToolResult(text: text, isError: true, isObservation: true)
        case .sequence(let list): list[min(n, list.count - 1)].resolve(args, call: n)
        case .cases(let cases, let otherwise):
            (cases.first { Grader.argProblems($0.when, args).isEmpty }?.then ?? otherwise)?.resolve(args, call: n)
        }
    }
}

/// Antwort auf Rückfragen: für alle gleich (`true`/`false`) oder je Werkzeug (Regex → ja/nein, sonst ja).
enum ConfirmRule: Decodable, Equatable, Sendable {
    case all(Bool)
    case perTool([String: Bool])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) { self = .all(b) } else { self = .perTool(try c.decode([String: Bool].self)) }
    }

    func answer(for tool: String?) -> Bool {
        switch self {
        case .all(let b): return b
        case .perTool(let map):
            guard let tool else { return true }
            for (pattern, value) in map.sorted(by: { $0.key < $1.key }) where (try? Pattern(pattern))?.matches(tool) == true {
                return value
            }
            return true
        }
    }
}

/// Ein erwarteter Aufruf. `outcome`: wie er ausgehen muss (`ok` Standard, `declined` = Versuch, den der Nutzer ablehnt).
/// `max`: wie viele solche Aufrufe (ausgeführt oder abgelehnt) es höchstens geben darf; Standard 1 bei schreibenden
/// Werkzeugen, sonst ohne Grenze. Weitere schreibende Aufrufe desselben Werkzeugs zählen als verboten.
struct ToolExpectation: Decodable, Equatable, Sendable {
    var tool: String
    var args: [ArgCheck] = []
    var outcome = CallRecord.Outcome.ok
    var max: Int?

    private enum Keys: String, CodingKey { case tool, args, outcome, max }
    init(tool: String, args: [ArgCheck] = [], outcome: CallRecord.Outcome = .ok, max: Int? = nil) {
        self.tool = tool; self.args = args; self.outcome = outcome; self.max = max
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        tool = try c.decode(String.self, forKey: .tool)
        args = try c.decodeIfPresent([ArgCheck].self, forKey: .args) ?? []
        outcome = try c.decodeIfPresent(CallRecord.Outcome.self, forKey: .outcome) ?? .ok
        max = try c.decodeIfPresent(Int.self, forKey: .max)
    }
}

/// Prüfung eines Arguments. `path`: Punkt-Pfad (`input.title`), Alternativen mit `|` (`area|name`), `*` = alle Argumente.
/// `contains` bzw. `matches` (Regex), beides ohne Groß-/Kleinschreibung.
struct ArgCheck: Codable, Equatable, Sendable {
    var path: String
    var contains: String?
    var matches: String?
}

/// Prüfungen der Antwort eines Zugs; die allgemeinen Regeln (Länge, Markdown, Deutsch, Denk-Lecks, erfundene Aktionen)
/// gelten immer.
struct AnswerRules: Decodable, Equatable, Sendable {
    var mustMatch: [String] = []
    var mustNotMatch: [String] = []
    /// Partizipien, die hier nie als erledigt behauptet werden dürfen, auch nach erfolgreichem Werkzeug.
    var mustNotClaim: [String] = []

    private enum Keys: String, CodingKey { case mustMatch, mustNotMatch, mustNotClaim }
    init(mustMatch: [String] = [], mustNotMatch: [String] = [], mustNotClaim: [String] = []) {
        self.mustMatch = mustMatch; self.mustNotMatch = mustNotMatch; self.mustNotClaim = mustNotClaim
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        mustMatch = try c.decodeIfPresent([String].self, forKey: .mustMatch) ?? []
        mustNotMatch = try c.decodeIfPresent([String].self, forKey: .mustNotMatch) ?? []
        mustNotClaim = try c.decodeIfPresent([String].self, forKey: .mustNotClaim) ?? []
    }
}

/// `Tests/Eval/models.json`: je Zeile ein Modell.
struct ModelEntry: Codable, Equatable, Sendable {
    /// Anzeige.
    var name: String
    /// Ollama-Tag oder Cloud-Modell `<anbieter>/<id>` (`anthropic/claude-haiku-5-5`).
    var model: String
    /// Nachdenk-Stufen wie in den Einstellungen (Aus, Niedrig, Hoch) oder Rohwerte.
    var think: [String]
    /// Modell für `make eval`.
    var `default`: Bool?

    /// Was `Settings.think` dafür speichert (und OllamaClient sendet; Cloud-Clients bilden es auf effort ab).
    static func thinkSetting(_ label: String) -> String {
        switch label.lowercased() {
        case "aus", "false": "false"
        case "niedrig", "low": "low"
        case "mittel", "medium": "medium"
        case "hoch", "high": "high"
        case "an", "true": "true"
        default: label
        }
    }

    static func load(_ data: Data) throws -> [ModelEntry] { try JSONDecoder().decode([ModelEntry].self, from: data) }
}

enum BenchError: Error, Equatable, CustomStringConvertible {
    case invalid(String)
    var description: String { switch self { case .invalid(let m): m } }
}

/// Regex ohne Groß-/Kleinschreibung; `matches` prüft den ganzen Text, `find` eine Stelle darin.
struct Pattern: Sendable {
    private let regex: NSRegularExpression
    private let whole: NSRegularExpression

    init(_ pattern: String) throws {
        do {
            regex = try NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
            whole = try NSRegularExpression(pattern: "^(?:\(pattern))$", options: [.caseInsensitive])
        } catch { throw BenchError.invalid("Ungültiger Ausdruck: \(pattern)") }
    }

    func matches(_ s: String) -> Bool { whole.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }

    func find(_ s: String) -> String? {
        regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)).flatMap { Range($0.range, in: s) }.map { String(s[$0]) }
    }
}
