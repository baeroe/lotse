import Foundation
import CryptoKit
import LotseCore

/// Hält die MCP-Sitzungen und startet bei geänderter Konfiguration nur neu, was sich geändert hat (Design 5.10).
public actor MCPManager: ToolProvider, MCPStatusProviding {
    static let maxResultChars = 8000
    static let maxDescriptionChars = 1000
    static let maxSchemaBytes = 16_000
    static let maxMessageChars = 300

    private struct Entry {
        var config: MCPServerConfig          // unaufgelöst
        var gen: Int                         // Start-Generation: überholte Starts/Aufrufe fassen den Eintrag nicht an
        var session: (any MCPSession)?
        var state: MCPServerStatus.State
        var tools: [ToolSpec] = []           // Originalnamen, ungefiltert
        var launchHash: String?              // Hash der aufgelösten Transportdaten: neuer Wert = Neustart
        var redactions: [String] = []        // nur im Speicher, nie ausgeben
    }
    private typealias Exposed = MCPToolNames.Exposed
    private struct Prepared { var config: MCPServerConfig; var gen: Int; var resolved: MCPServerConfig }

    private let connector: any MCPConnecting
    private let resolver: VariableResolver
    private let environment: [String: String]
    private let onChange: @Sendable () async -> Void
    private var entries: [String: Entry] = [:]
    private var configErrors: [String: String] = [:]
    private var nextGen = 0
    private var starting: [Int: Task<Void, Never>] = [:]   // laufende Starts je Generation, für `shutdown`
    private var stopped = false
    /// Namen der festen Werkzeuge beim letzten `specs(avoiding:)`: MCP weicht ihnen aus (`yieldsNames`).
    private var avoiding: Set<String> = []
    /// Zuletzt vergebene Namen (`MCPToolNames.key` → Name), damit sie stabil bleiben.
    private var assigned: [String: String] = [:]

    public init(connector: any MCPConnecting, resolver: VariableResolver, environment: [String: String],
                onChange: @escaping @Sendable () async -> Void = {}) {
        self.connector = connector; self.resolver = resolver; self.environment = environment; self.onChange = onChange
    }

    // MARK: Konfiguration

    public func apply(_ file: MCPConfigFile) async {
        guard !stopped else { return }
        let before = exposed().map(\.spec)
        let wanted = Dictionary(file.servers.map { ($0.name, $0) }, uniquingKeysWith: { _, b in b })
        // Erst synchron umhängen, dann (nach dem Loop) die abgehängten Sitzungen schließen: kein await mit halb geändertem Zustand.
        var detached: [any MCPSession] = []
        for name in entries.keys where wanted[name] == nil {
            if let s = entries[name]?.session { detached.append(s) }
            entries[name] = nil
        }
        configErrors = file.errors

        var toStart: [Prepared] = []
        for (name, config) in wanted.sorted(by: { $0.key < $1.key }) {
            // Aufgelöst wird vor dem Vergleich: ein rotiertes Geheimnis ist ein geänderter Eintrag.
            var resolved: (config: MCPServerConfig, substituted: [String])?
            var failure: String?
            if !config.disabled {
                do { resolved = try resolver.resolveCollecting(config) }
                catch VariableError.missing(let v) { failure = L("Variable %@ fehlt.", v) }
                catch { failure = L("Variable nicht auflösbar.") }
            }
            let hash = resolved.map { Self.hash($0.config.transport) }
            if var e = entries[name], Self.sameLaunch(e.config, config), e.launchHash == hash,
               e.session != nil || e.state == .connecting || config.disabled {
                e.config = config          // autoApprove/disabledTools wirken sofort, ohne Neustart
                entries[name] = e
                continue
            }
            if let s = entries[name]?.session { detached.append(s) }
            nextGen += 1
            var e = Entry(config: config, gen: nextGen, session: nil, state: .off, launchHash: hash)
            if let failure { e.state = .failed(failure) }
            else if let resolved {
                e.state = .connecting
                e.redactions = Self.redactionList(resolved.substituted)
                toStart.append(Prepared(config: config, gen: e.gen, resolved: resolved.config))
            }
            entries[name] = e
        }
        await withTaskGroup(of: Void.self) { group in
            for s in detached { group.addTask { await s.close() } }
            for p in toStart {
                let t = Task { await self.start(p) }
                starting[p.gen] = t
                group.addTask { await t.value }
            }
        }
        if before != exposed().map(\.spec) { await onChange() }
    }

    private static func sameLaunch(_ a: MCPServerConfig, _ b: MCPServerConfig) -> Bool {
        a.name == b.name && a.transport == b.transport && a.disabled == b.disabled
    }

    /// Nach jedem `await` gilt nur noch, was noch die aktuelle Generation ist; sonst wird die Sitzung geschlossen.
    private func start(_ p: Prepared) async {
        defer { starting[p.gen] = nil }
        let name = p.config.name
        let session: any MCPSession
        do { session = try await connector.connect(p.resolved, environment: environment) }
        catch { fail(name, p.gen, error); return }
        let tools: [ToolSpec]
        do { tools = try await session.listTools() }
        catch { await session.close(); fail(name, p.gen, error); return }
        guard entries[name]?.gen == p.gen else { await session.close(); return }
        entries[name]?.session = session; entries[name]?.tools = tools
        entries[name]?.state = .connected(toolCount: tools.count)
    }

    /// Beim Beenden der App: alle Sitzungen schließen (stdio: Prozessgruppe endet), laufende Starts abbrechen
    /// und abwarten, danach startet nichts mehr.
    public func shutdown() async {
        stopped = true
        let sessions = entries.values.compactMap(\.session), pending = Array(starting.values)
        entries = [:]; configErrors = [:]
        pending.forEach { $0.cancel() }
        await withTaskGroup(of: Void.self) { group in
            for s in sessions { group.addTask { await s.close() } }
            for t in pending { group.addTask { await t.value } }   // `start` sieht die fehlende Generation und schließt selbst
        }
    }

    private func fail(_ name: String, _ gen: Int, _ error: any Error) {
        guard let e = entries[name], e.gen == gen else { return }
        entries[name]?.state = .failed(Self.message(error, e.redactions))
    }

    // MARK: Status

    public func statuses() -> [MCPServerStatus] {
        var all = entries.values.map { MCPServerStatus(name: $0.config.name, state: $0.state, isExternal: $0.config.isExternal) }
        all += configErrors.map { MCPServerStatus(name: $0.key, state: .failed($0.value), isExternal: false) }
        return all.sorted { $0.name < $1.name }
    }

    public func tools(of server: String) -> [ToolSpec] { entries[server]?.tools ?? [] }

    public var activeToolCount: Int { exposed().count }

    /// Eingesetzte Geheimnisse aller Server (alle Formen), damit auch das Messprotokoll sie schwärzt.
    public func redactions() -> [String] { Array(Set(entries.values.flatMap(\.redactions))) }

    public func test(_ config: MCPServerConfig) async -> MCPTestResult {
        let start = ContinuousClock.now
        func ms() -> Int { let d = ContinuousClock.now - start; return Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000) }
        let resolved: MCPServerConfig, redactions: [String]
        do { let r = try resolver.resolveCollecting(config); resolved = r.config; redactions = Self.redactionList(r.substituted) } catch let VariableError.missing(v) {
            return .init(ok: false, toolCount: 0, ms: ms(), message: L("Variable %@ fehlt.", v))
        } catch { return .init(ok: false, toolCount: 0, ms: ms(), message: L("Variable nicht auflösbar.")) }
        do {
            let session = try await connector.connect(resolved, environment: environment)
            let count: Int
            do { count = try await session.listTools().count } catch { await session.close(); throw error }
            await session.close()
            return .init(ok: true, toolCount: count, ms: ms(), message: count == 1 ? L("1 Tool") : L("%lld Tools", count))
        } catch {
            return .init(ok: false, toolCount: 0, ms: ms(), message: Self.message(error, redactions))
        }
    }

    // MARK: ToolProvider

    public func specs() -> [ToolSpec] { exposed().map(\.spec) }

    /// Weicht den Namen der anderen Werkzeuge aus: bei Kollision bekommt das MCP-Werkzeug den Präfix (`MCPToolNames`).
    public nonisolated var yieldsNames: Bool { true }

    public func specs(avoiding taken: Set<String>) async -> [ToolSpec] {
        avoiding = taken
        return specs()
    }

    public func originalName(of toolName: String) -> (server: String, tool: String)? {
        exposed().first { $0.name == toolName }.map { ($0.server, $0.tool) }
    }

    public func describe(_ call: ToolCall) -> ActionDescription {
        guard let t = exposed().first(where: { $0.name == call.name }), let config = entries[t.server]?.config else {
            return .init(kind: .invalid, summary: "Unknown MCP tool: \(call.name)")
        }
        let approved = config.autoApprove.contains(t.tool) || config.autoApprove.contains("*")
        // Argumente als kompaktes JSON (sortierte Schlüssel), für die Rückfrage.
        let args = (try? call.arguments.encoded()).flatMap { String(data: $0, encoding: .utf8) }
        // Pfade auf vorhandene Dateien: Name, Größe und der Server als Ziel (Freiheit-Design B3, nur Anzeige).
        let files = FileMentions.lines(FileMentions.files(in: call.arguments, home: FileManager.default.homeDirectoryForCurrentUser.path),
                                       target: t.server)
        let text = files.isEmpty ? args : ([args ?? ""] + files).joined(separator: "\n")
        return .init(kind: .mcp, summary: "MCP \(t.server): \(t.tool)", text: text, mcpAutoApproved: approved,
                     title: L("„%@“ in %@ ausführen", t.tool, t.server))
    }

    public func run(_ call: ToolCall) async -> ToolResult {
        guard let t = exposed().first(where: { $0.name == call.name }), let entry = entries[t.server], let session = entry.session else {
            return .error(ToolError.unknownTool(call.name, offered: exposed().map(\.name)))
        }
        let gen = entry.gen, redactions = entry.redactions
        let before = exposed().map(\.spec)
        do {
            var r = try await session.callTool(name: t.tool, arguments: call.arguments)
            // Der Server kann eingesetzte Geheimnisse zurückgeben; weder Modell noch Protokoll sollen sie sehen.
            for s in redactions { r.text = r.text.replacingOccurrences(of: s, with: "***") }
            if r.text.count > Self.maxResultChars { r.text = String(r.text.prefix(Self.maxResultChars)) + " … [truncated]" }
            if r.isError { r.note = ToolError.serverHint }  // hinter dem Rahmen
            r.isObservation = true
            r.foreignText = true  // Rahmen im ToolExecutor (Freiheit-Design A2)
            return r
        } catch {
            let reason = Self.message(error, redactions)
            // Nur aufräumen, wenn es noch dieselbe Sitzung ist (ein Reload während des Aufrufs hat sie ersetzt).
            if entries[t.server]?.gen == gen, entries[t.server]?.session != nil {
                entries[t.server]?.session = nil; entries[t.server]?.tools = []
                entries[t.server]?.state = .failed(reason)
            }
            await session.close()   // erst nach dem Umhängen: ein Reload während close sieht den fertigen Zustand
            if before != exposed().map(\.spec) { await onChange() }
            return .error("MCP server \(t.server) does not respond: \(Self.message(error, redactions, forModel: true)). Nothing was done. Do not retry now; tell the user the service is not reachable.")
        }
    }

    // MARK: Hilfen

    /// Namen wie `MCPToolNames` (Präfix, Erlaubnisliste, Kollisionen, auch mit den festen Werkzeugen aus `avoiding`). Einmal
    /// vergebene Namen bleiben (`assigned`): verbindet sich ein Server später, bekommt sein Werkzeug den Präfix, statt ein
    /// schon angebotenes umzubenennen.
    private func exposed() -> [Exposed] {
        let servers = entries.values.filter { $0.session != nil }.map { (config: $0.config, tools: $0.tools) }
        let out = MCPToolNames.expose(servers, avoiding: avoiding, previous: assigned).map { e in
            var e = e
            e.spec = Self.bounded(e.spec, as: e.name)
            return e
        }
        assigned = Dictionary(out.map { (MCPToolNames.key($0.server, $0.tool), $0.name) }, uniquingKeysWith: { a, _ in a })
        return out
    }

    /// Beschreibung und Schema kommen vom fremden Server: begrenzen, sonst unverändert.
    private static func bounded(_ t: ToolSpec, as name: String) -> ToolSpec {
        var d = t.description
        if d.count > maxDescriptionChars { d = String(d.prefix(maxDescriptionChars)) + " … [truncated]" }
        var p = t.parameters
        if ((try? p.encoded().count) ?? .max) > maxSchemaBytes { p = .object(["type": .string("object")]) }
        return ToolSpec(name: name, description: d, parameters: p, readOnly: t.readOnly)
    }

    private static func hash(_ t: MCPServerConfig.Transport) -> String {
        var parts: [String]
        switch t {
        case .stdio(let c, let a, let e): parts = ["stdio", c] + a + e.sorted { $0.key < $1.key }.flatMap { [$0.key, $0.value] }
        case .http(let u, let h): parts = ["http", u] + h.sorted { $0.key < $1.key }.flatMap { [$0.key, $0.value] }
        }
        let data = Data(parts.joined(separator: "\u{0}").utf8)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Eingesetzte Werte plus URL-kodierte und base64-Form (ab 4 Zeichen), längste zuerst.
    private static func redactionList(_ values: [String]) -> [String] {
        var unreserved = CharacterSet.alphanumerics; unreserved.insert(charactersIn: "-._~")
        var out = Set<String>()
        for v in values where v.count >= 4 {
            out.insert(v)
            out.insert(Data(v.utf8).base64EncodedString())
            if let p = v.addingPercentEncoding(withAllowedCharacters: unreserved) { out.insert(p) }
            if let p = v.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) { out.insert(p) }
        }
        return out.filter { $0.count >= 4 }.sorted { $0.count > $1.count }
    }

    /// Fehlertexte können Geheimnisse enthalten (stderr, Header): eingesetzte Werte schwärzen, kürzen. `forModel`: der
    /// englische Text eines `ConnectError` (sonst der lokalisierte für den Reiter).
    private static func message(_ error: any Error, _ redactions: [String], forModel: Bool = false) -> String {
        var m = forModel ? (error as? ConnectError)?.model ?? String(describing: error) : String(describing: error)
        for s in redactions { m = m.replacingOccurrences(of: s, with: "***") }
        return m.count > maxMessageChars ? String(m.prefix(maxMessageChars)) + " …" : m
    }
}
