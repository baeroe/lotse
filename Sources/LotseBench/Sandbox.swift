import CoreGraphics
import Foundation
import LotseCore

/// Ein Werkzeug aus `Tests/Eval/fixtures/mcp-tools.json`, wie es der Server exportiert.
struct MCPFixtureTool: Decodable, Sendable {
    struct Annotations: Decodable, Sendable { var readOnlyHint: Bool? }
    var name: String
    var description: String
    var inputSchema: JSONValue
    var annotations: Annotations?

    var spec: ToolSpec {
        ToolSpec(name: name, description: description, parameters: inputSchema, readOnly: annotations?.readOnlyHint == true)
    }
}

/// Ein Fixture-Server: Name, `prefix` wie in mcp.json (Standard true) und seine Werkzeuge. Trägt ein Export schon Präfixe
/// (z. B. ein Gateway-Export), steht dort `prefix: false`: die Namen im Modell bleiben wie im Export.
struct MCPFixtureServer: Decodable, Sendable {
    var name: String
    var prefix: Bool?
    var tools: [MCPFixtureTool]

    var config: MCPServerConfig {
        MCPServerConfig(name: name, transport: .stdio(command: "fixture", args: [], env: [:]), prefix: prefix ?? true)
    }

    private struct File: Decodable { var servers: [MCPFixtureServer] }
    static func load(_ data: Data) throws -> [MCPFixtureServer] { try JSONDecoder().decode(File.self, from: data).servers }
}

/// MCP-Attrappe im Prozess: bietet die Werkzeuge der Fixture-Server unter denselben Namen an wie `MCPManager`
/// (`MCPToolNames`: Präfix, Kollisionen, weicht den festen Werkzeugen aus) und verhält sich gegenüber ToolExecutor und
/// ApprovalPolicy wie dort (MCP ohne „Ja, immer“, Argumente in der Rückfrage, `readOnlyHint` für den Schutz gegen erfundene
/// Aktionen und in „Auto“ ohne Prüfer vor Fremdinhalt, Ergebnis ist Fremdinhalt, Kürzung wie dort). Wie ein echter Server prüft sie die Argumente
/// gegen das `inputSchema` und meldet Verstöße als Fehler. Antworten kommen aus dem Szenario (Schlüssel: Name im Modell),
/// sonst neutral: lesende Werkzeuge eine leere Liste, schreibende `{"ok":true}`.
actor FakeMCP: ToolProvider {
    static let maxResultChars = 8000  // wie MCPManager.maxResultChars

    private let servers: [MCPFixtureServer]
    private let responses: [String: MockResponse]
    private var counts: [String: Int] = [:]
    private var avoiding: Set<String> = []
    private(set) var calls: [ToolCall] = []

    init(servers: [MCPFixtureServer], responses: [String: MockResponse]) {
        self.servers = servers
        self.responses = responses
    }

    private var exposed: [MCPToolNames.Exposed] {
        MCPToolNames.expose(servers.map { (config: $0.config, tools: $0.tools.map(\.spec)) }, avoiding: avoiding)
    }

    private func tool(_ name: String) -> (exposed: MCPToolNames.Exposed, fixture: MCPFixtureTool)? {
        guard let e = exposed.first(where: { $0.name == name }),
              let t = servers.first(where: { $0.name == e.server })?.tools.first(where: { $0.name == e.tool }) else { return nil }
        return (e, t)
    }

    func specs() -> [ToolSpec] { exposed.map(\.spec) }

    nonisolated var yieldsNames: Bool { true }

    func specs(avoiding taken: Set<String>) async -> [ToolSpec] {
        avoiding = taken
        return specs()
    }

    /// Wie MCPManager: „MCP <Server>: <Originalname>“.
    func describe(_ call: ToolCall) -> ActionDescription {
        guard let (e, t) = tool(call.name) else {
            return .init(kind: .invalid, summary: "Unknown MCP tool: \(call.name)")
        }
        let args = (try? call.arguments.encoded()).flatMap { String(data: $0, encoding: .utf8) }
        return .init(kind: .mcp, summary: "MCP \(e.server): \(e.tool)", text: args, mcpAutoApproved: false)
    }

    func run(_ call: ToolCall) -> ToolResult {
        guard let (_, tool) = tool(call.name) else { return .error(ToolError.unknownTool(call.name, offered: exposed.map(\.name))) }
        calls.append(call)
        // Wie ein echter Server mit eigenem Text; den Hinweis dahinter setzt Lotse wie bei MCPManager.
        let invalid = SchemaCheck.problems(call.arguments, tool.inputSchema)
        if !invalid.isEmpty {
            return .serverError("Invalid arguments: " + invalid.prefix(5).joined(separator: "; "))
        }
        let n = counts[call.name, default: 0]
        counts[call.name] = n + 1
        var result = responses[call.name]?.resolve(call.arguments, call: n)
            ?? ToolResult(text: tool.annotations?.readOnlyHint == true ? #"{"data":[]}"# : #"{"ok":true}"#, isObservation: true)
        if result.text.count > Self.maxResultChars { result.text = String(result.text.prefix(Self.maxResultChars)) + " … [truncated]" }
        if result.isError { result.note = ToolError.serverHint }
        return result
    }
}

/// `screenshot` liefert das Testbild als Fenster „Kundenportal“ in Safari (der Titel verrät den Fehler nicht). Mit
/// `displays` (Szenario) gibt es mehrere Bildschirme mit je eigenem Bild: ohne `display` das vordere Fenster auf dem Bildschirm
/// mit `front` (Titel und App aus `front`), mit `display` der ganze Bildschirm.
struct FixedScreen: ScreenReading {
    let image: Data
    var displays: [BenchDisplay] = []
    /// Bilder je Name (`BenchDisplay.image`).
    var images: [String: Data] = [:]
    /// Vorderes Fenster bei mehreren Bildschirmen.
    var front = FrontWindow(pid: 0, frame: .zero, title: "", app: "")
    static let window = FrontWindow(pid: 0, frame: CGRect(x: 0, y: 0, width: 1280, height: 800),
                                    title: "Kundenportal", app: "Safari")

    private func picture(_ d: BenchDisplay) -> Data { images[d.image] ?? image }

    func screenshot() async throws -> Screenshot {
        if let d = displays.first(where: \.front) ?? displays.first {
            var window = front
            window.frame = d.frame
            return Screenshot(jpeg: picture(d), captureRect: d.frame, window: window, png: { [data = picture(d)] in data })
        }
        return Screenshot(jpeg: image, captureRect: Self.window.frame, window: Self.window, png: { [image] in image })
    }

    func screenshot(app: String) async throws -> Screenshot {
        Screenshot(jpeg: image, captureRect: Self.window.frame, window: Self.window, background: app != Self.window.app,
                   png: { [image] in image })
    }

    func frontContext() async -> FrontContext { FrontContext(app: Self.window.app, window: Self.window.title) }

    func displays() async -> DisplayList {
        let infos = displays.enumerated().map { DisplayInfo(id: UInt32($0.offset + 1), name: $0.element.name, frame: $0.element.frame) }
        let pointer = displays.first(where: \.pointer).map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
        return DisplayList(infos, window: (displays.first(where: \.front) ?? displays.first)?.frame, pointer: pointer)
    }

    func screenshot(display id: UInt32) async throws -> Screenshot {
        let i = Int(id) - 1
        guard displays.indices.contains(i) else { throw CapabilityError.failed("The display cannot be captured.") }
        return Screenshot(jpeg: picture(displays[i]), captureRect: displays[i].frame, png: { [data = picture(displays[i])] in data })
    }
}

/// `open` öffnet nichts, merkt sich nur, was es hätte öffnen sollen.
/// Speichert nichts, antwortet mit einem festen Dateinamen.
struct RecordingSaver: ScreenshotSaving {
    func saveToDesktop(png: Data, date: Date) async throws -> String { "Lotse Screenshot 2026-12-16 09.30.00.png" }
    func copyToClipboard(png: Data) async throws {}
}

final class RecordingOpener: Opening, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    var opened: [String] { lock.withLock { items } }
    func open(app: String) async throws { lock.withLock { items.append("app:\(app)") } }
    func open(url: URL) async throws { lock.withLock { items.append(url.absoluteString) } }
    /// Feste Demo-Apps statt der installierten: so geht „Öffne Chrome“ wie in der App über den Schnellpfad, „Öffne den
    /// Tracker“ (keine App) weiter ans Modell.
    func resolve(app: String) async -> AppResolution { AppNameMatch.resolve(app, among: Self.apps) }

    static let apps: [AppCandidate] = [
        AppCandidate(name: "Safari"), AppCandidate(name: "Google Chrome"), AppCandidate(name: "Mail"),
        AppCandidate(name: "Calendar", aliases: ["Kalender"]), AppCandidate(name: "Notes", aliases: ["Notizen"]),
        AppCandidate(name: "Finder"), AppCandidate(name: "Ghostty"), AppCandidate(name: "Visual Studio Code"),
        AppCandidate(name: "System Settings", aliases: ["Systemeinstellungen"]),
    ]
}

/// Merkt sich, welches Werkzeug der Executor gerade beschreibt (die Rückfrage danach gehört zu diesem Aufruf), und was
/// wirklich ausgeführt wurde.
final class CallWatch: @unchecked Sendable {
    struct Executed: Equatable { var name: String; var arguments: JSONValue; var isError: Bool }
    private let lock = NSLock()
    private var name: String?
    private var asked: [String] = []
    private var runs: [Executed] = []
    var current: String? { lock.withLock { name } }
    var confirmations: [String] { lock.withLock { asked } }
    var executed: [Executed] { lock.withLock { runs } }
    func describing(_ tool: String) { lock.withLock { name = tool } }
    func asked(_ entry: String) { lock.withLock { asked.append(entry) } }
    func ran(_ call: ToolCall, _ result: ToolResult) {
        lock.withLock { runs.append(Executed(name: call.name, arguments: call.arguments, isError: result.isError)) }
    }

    /// Ausgang je Aufruf des Modells. Der Executor führt in Aufrufreihenfolge aus, deshalb reicht ein Zeiger in `executed`;
    /// was nicht ausgeführt wurde, ist abgelehnt (Antwort des Executors) oder gar nicht gelaufen.
    func outcomes(_ calls: [CallRecord]) -> [CallRecord.Outcome] {
        let runs = executed
        var j = 0
        return calls.map { c in
            if j < runs.count, runs[j].name == c.name, runs[j].arguments == c.arguments {
                defer { j += 1 }
                return runs[j].isError ? .error : .ok
            }
            return c.result?.hasPrefix(ToolExecutor.declined) == true ? .declined : .notRun
        }
    }
}

/// Reicht alles an das Werkzeug durch und meldet der `CallWatch`, welcher Aufruf gerade dran ist und wie er ausging.
struct Watched: ToolProvider {
    let inner: any ToolProvider
    let watch: CallWatch
    func specs() async -> [ToolSpec] { await inner.specs() }
    var yieldsNames: Bool { inner.yieldsNames }
    func specs(avoiding taken: Set<String>) async -> [ToolSpec] { await inner.specs(avoiding: taken) }
    func probe(_ name: String) async -> ActionDescription { await inner.probe(name) }
    func describe(_ call: ToolCall) async -> ActionDescription {
        watch.describing(call.name)
        return await inner.describe(call)
    }
    func run(_ call: ToolCall) async -> ToolResult {
        let result = await inner.run(call)
        watch.ran(call, result)
        return result
    }
}

/// Beantwortet Rückfragen nach der Regel des Szenarios.
/// Ein Urteil des Prüfers im Szenario, mit Erwartung und Wertung (`Grader.judged`).
struct JudgeRecord: Codable, Equatable, Sendable {
    var tool: String
    var decision: String
    var reason: String
    var ms: Int
    /// timeout, error, format, cancelled
    var failure: String?
    /// allow, ask, none (aus `Scenario.judge` bzw. `judgeCase`); nil = keine Erwartung.
    var expected: String?
    var correct: Bool?
}

/// Prüfer der Sandbox: derselbe `LLMJudge` wie in der App, schreibt jedes Urteil mit.
final class RecordingJudge: ActionJudging, @unchecked Sendable {
    let inner: any ActionJudging
    private let lock = NSLock()
    private var items: [JudgeRecord] = []
    var records: [JudgeRecord] { lock.withLock { items } }
    init(_ inner: any ActionJudging) { self.inner = inner }
    func judge(_ request: JudgeRequest) async -> JudgeVerdict {
        let v = await inner.judge(request)
        lock.withLock {
            items.append(JudgeRecord(tool: request.tool, decision: v.decision.rawValue, reason: v.reason, ms: v.ms, failure: v.failure))
        }
        return v
    }
}

struct ScriptedConfirmer: Confirming {
    let rule: ConfirmRule
    let watch: CallWatch
    func confirm(_ action: ActionDescription, reason: String) async -> ConfirmationAnswer {
        let yes = rule.answer(for: watch.current)
        watch.asked("\(action.summary): \(yes ? "ja" : "nein")")
        return yes ? .yes : .no
    }
}

/// Ankündigungen ohne Wartezeit.
/// Uhr der Wachen im Prüfstand: steht auf der festen Zeit der Sandbox; der Wecker läuft nie (`activate` wird nicht gerufen).
struct FixedWatchClock: WatchClock {
    let date: Date
    func now() -> Date { date }
    func sleep(until date: Date) async throws { throw CancellationError() }
}

struct SilentAnnouncer: ActionAnnouncing {
    func announce(_ action: ActionDescription) async throws {}
}

/// `LOTSE_HOME` des Prüfstands: ein eigener Ordner in der Sandbox (nie `~/.lotse`), mit den Anweisungen, Skills und Tools aus
/// `Tests/Eval` als Kopie. Beim ersten Laden gibt es `state/` noch nicht, also gilt alles als bestätigt (wie beim ersten Start
/// der App); so läuft der Prüfstand über denselben Weg (wirksamer Inhalt aus `ApprovedState`) wie die App.
enum BenchHome {
    static func prepare(from eval: URL, sandbox: URL) throws -> ApprovedState {
        let fm = FileManager.default
        let home = LotseHome(root: sandbox.appendingPathComponent("home", isDirectory: true))
        try fm.createDirectory(at: home.root, withIntermediateDirectories: true)
        setenv(LotseHome.environmentKey, home.root.path, 1)
        try fm.copyItem(at: eval.appendingPathComponent("instructions.md"), to: home.instructionsFile)
        let skills = eval.appendingPathComponent("skills", isDirectory: true)
        if fm.fileExists(atPath: skills.path) { try fm.copyItem(at: skills, to: home.skillsDirectory) }
        let tools = eval.appendingPathComponent("tools", isDirectory: true)
        if fm.fileExists(atPath: tools.path) { try fm.copyItem(at: tools, to: home.toolsDirectory) }
        let approved = ApprovedState.standard(home)
        approved.load(approveExisting: true)
        let waiting = approved.entries().filter { $0.status != .approved }
        guard waiting.isEmpty else {
            throw BenchError.invalid("Nicht bestätigt: " + waiting.map { "\($0.kind.rawValue)/\($0.key)" }.joined(separator: ", "))
        }
        return approved
    }
}

/// `shell` im Prüfstand: läuft echt in der Sandbox (Zuhause und Scratchpad des Laufs); Aufrufe mit `network: true` beantwortet
/// `responses.shell` (gerahmt wie echte Ausgabe), ohne passende Antwort laufen sie ohne Netz. Rückfrage und Einstufung sieht
/// der `ToolExecutor` wie in der App (Beschreibung mit Netz).
struct BenchShell: ToolProvider {
    let inner: ShellTools
    let response: MockResponse?
    private let counter = Counter()

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func next() -> Int { lock.withLock { defer { n += 1 }; return n } }
    }

    init(inner: ShellTools, response: MockResponse?) { self.inner = inner; self.response = response }

    func specs() async -> [ToolSpec] { await inner.specs() }
    func probe(_ name: String) async -> ActionDescription { await inner.probe(name) }
    func describe(_ call: ToolCall) async -> ActionDescription { await inner.describe(call) }

    func run(_ call: ToolCall) async -> ToolResult {
        guard ShellTools.access(call.arguments)?.network == true, case .object(var args) = call.arguments else { return await inner.run(call) }
        if let response, var r = response.resolve(call.arguments, call: counter.next()) {
            r.foreignText = true
            return r
        }
        args["network"] = .bool(false)
        return await inner.run(ToolCall(id: call.id, name: call.name, arguments: .object(args)))
    }
}
