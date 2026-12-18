import Foundation
import LotseCore
import Observation

public struct MCPPair: Equatable, Identifiable, Sendable {
    /// Stabil für `ForEach`, damit Zeilen beim Löschen nicht über Indizes angesprochen werden.
    public let id = UUID()
    public var key: String
    public var value: String
    public init(key: String, value: String) { self.key = key; self.value = value }
    public static func == (a: Self, b: Self) -> Bool { a.key == b.key && a.value == b.value }
}

/// Eingaben des Bearbeiten-Blatts. Werte bleiben, wie getippt (`${NAME}`-Platzhalter); aufgelöst wird nie.
public struct MCPServerDraft: Equatable, Sendable {
    public var name: String
    public var isHTTP: Bool
    public var commandLine: String
    public var url: String
    public var pairs: [MCPPair]
    /// Tool-Auswahl wandert mit dem Entwurf und wird erst mit „Sichern“ geschrieben.
    public var disabledTools: [String]
    public var autoApprove: [String]
    /// Erlaubnisliste (`tools` in mcp.json); nil = alle außer `disabledTools`.
    public var allowList: [String]?
    /// Servername als Präfix vor den Werkzeugnamen (`prefix`, Standard an).
    public var prefix: Bool
    public init(name: String, isHTTP: Bool, commandLine: String, url: String, pairs: [MCPPair],
                disabledTools: [String] = [], autoApprove: [String] = [], allowList: [String]? = nil, prefix: Bool = true) {
        self.name = name; self.isHTTP = isHTTP; self.commandLine = commandLine; self.url = url; self.pairs = pairs
        self.disabledTools = disabledTools; self.autoApprove = autoApprove; self.allowList = allowList; self.prefix = prefix
    }

    public func isToolEnabled(_ tool: String) -> Bool { !disabledTools.contains(tool) && (allowList?.contains(tool) ?? true) }
    public func isAutoApproved(_ tool: String) -> Bool { autoApprove.contains(tool) }
    /// Mit Erlaubnisliste: auf die Liste bzw. herunter; sonst über `disabledTools`.
    public mutating func setToolEnabled(_ tool: String, _ on: Bool) {
        if var list = allowList {
            Self.toggle(&list, tool, on)
            allowList = list
            if on { disabledTools.removeAll { $0 == tool } }
        } else {
            Self.toggle(&disabledTools, tool, !on)
        }
    }
    public mutating func setAutoApprove(_ tool: String, _ on: Bool) { Self.toggle(&autoApprove, tool, on) }

    /// Erlaubnisliste an: sie beginnt mit genau den Werkzeugen, die gerade an sind (es ändert sich nichts); aus: alle außer
    /// den abgeschalteten.
    public mutating func setUsesAllowList(_ on: Bool, tools: [String]) {
        guard on != (allowList != nil) else { return }
        allowList = on ? tools.filter(isToolEnabled) : nil
    }

    /// Wie viele der Werkzeuge an sind.
    public func activeCount(_ tools: [String]) -> Int { tools.filter(isToolEnabled).count }
    private static func toggle(_ list: inout [String], _ tool: String, _ present: Bool) {
        list.removeAll { $0 == tool }
        if present { list.append(tool) }
    }
}

public struct MCPRow: Equatable, Identifiable, Sendable {
    public var id: String { name }
    public var name: String
    public var enabled: Bool
    public var statusText: String
    public var toolCount: Int?
    public var isExternal: Bool
    public var isError: Bool
    public var isConnecting: Bool
    /// Wartet auf Bestätigung (neu oder von außen geändert); nil, wenn bestätigt.
    public var approval: String? = nil
    /// Aus einem Paket: Herkunft (`github:user/repo@abc1234`, „lokal: …“).
    public var origin: PackOrigin? = nil
}

public struct MCPToolRow: Equatable, Identifiable, Sendable {
    public var id: String { name }
    public var name: String
    public var enabled: Bool
    public var autoApprove: Bool
}

public protocol SecretStoring: Sendable {
    func names() -> [String]
    func set(_ name: String, value: String) throws
    func delete(_ name: String) throws
}

public struct KeychainSecrets: SecretStoring {
    public init() {}
    public func names() -> [String] { Keychain.names() }
    public func set(_ name: String, value: String) throws { try Keychain.set(name, value: value) }
    public func delete(_ name: String) throws { try Keychain.delete(name) }
}

/// Zustand des Reiters „MCP-Server“. Liest und schreibt dieselbe mcp.json wie von Hand; der ConfigWatcher macht Änderungen wirksam.
@Observable public final class MCPSettingsViewModel {
    private let fileURL: URL
    private let manager: any MCPStatusProviding
    private let secrets: SecretStoring
    /// Bestätigter Stand (nil in Tests und Bildern): Änderungen aus dem Reiter gelten als bestätigt, solange der Eintrag es war.
    private let approved: ApprovedState?
    /// Wechselt zum Reiter „Änderungen“ (Knopf neben „Wartet auf Bestätigung“).
    @ObservationIgnored public var onReview: (() -> Void)?
    /// Letzter gültig gelesener Stand.
    private var file = MCPConfigFile.empty
    /// Hängt Änderungen hintereinander (wie in `SettingsViewModel`), damit Lesen-Ändern-Speichern nie zwei Änderungen überschreibt.
    private var pending: Task<Void, Never>?

    public private(set) var rows: [MCPRow] = []
    public private(set) var fileError: String?
    public private(set) var activeToolCount = 0
    public private(set) var secretNames: [String] = []
    public private(set) var secretError: String?
    /// Zählt Aktualisierungen; ein langsamer, älterer Abruf verwirft sein Ergebnis.
    private var refreshGeneration = 0

    public static var invalidMessage: String { L("mcp.json ist ungültig. Bitte erst die Datei reparieren.") }
    /// Ab so vielen aktiven Werkzeugen rät der Reiter zur Erlaubnisliste.
    public static let manyTools = 30
    public static var manyToolsHint: String { L("Viele Werkzeuge machen das Modell langsamer und ungenauer.") }

    /// „N Werkzeuge aktiv“.
    public static func activeText(_ n: Int) -> String { n == 1 ? L("1 Werkzeug aktiv") : L("%lld Werkzeuge aktiv", n) }

    public init(fileURL: URL, manager: any MCPStatusProviding, secrets: SecretStoring, approved: ApprovedState? = nil) {
        self.fileURL = fileURL; self.manager = manager; self.secrets = secrets; self.approved = approved
    }

    // MARK: Lesen

    public func reload() async {
        await chained { _ = self.readFile() }
        secretNames = secrets.names()
        await refresh()
    }

    /// Fragt die Status nach, solange ein Server verbindet. Hört auf bei ungültiger Datei, Abbruch (Reiter oder Fenster zu)
    /// und nach `maxTicks`; ein Server, den der Manager nicht kennt, bliebe sonst ewig „verbindet“. Fasst den Schlüsselbund nie an.
    public func pollWhileConnecting(maxTicks: Int = 60, interval: Duration = .seconds(1)) async {
        var ticks = 0
        while ticks < maxTicks, fileError == nil, rows.contains(where: \.isConnecting) {
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled else { return }
            await refresh()
            ticks += 1
        }
    }

    /// Nil: ungültig (fileError gesetzt, letzter Stand bleibt). Fehlende Datei zählt als leer.
    private func readFile() -> MCPConfigFile? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { fileError = nil; file = .empty; return file }
        do {
            file = try MCPConfigFile.parse(Data(contentsOf: fileURL))
            fileError = nil
            return file
        } catch is CocoaError {
            fileError = L("mcp.json lässt sich nicht lesen. Der letzte gültige Stand bleibt aktiv.")
        } catch {
            // Kein Fehlertext aus dem Parser: er könnte Ausschnitte der Datei (Geheimnisse) enthalten.
            fileError = L("mcp.json ist kein gültiges JSON. Der letzte gültige Stand bleibt aktiv.")
        }
        return nil
    }

    private func refresh() async {
        refreshGeneration += 1
        let generation = refreshGeneration
        let count = await manager.activeToolCount
        let all = await manager.statuses()
        let origins = if let approved { await PackManager.origins(of: approved.home) } else { [String: PackOrigin]() }
        guard generation == refreshGeneration else { return }
        activeToolCount = count
        guard fileError == nil else { return }
        let statuses = Dictionary(all.map { ($0.name, $0) }, uniquingKeysWith: { $1 })
        let configs = Dictionary(file.servers.map { ($0.name, $0) }, uniquingKeysWith: { $1 })
        rows = Set(statuses.keys).union(configs.keys).union(file.errors.keys).sorted().map { name in
            let state = statuses[name]?.state
                ?? file.errors[name].map { .failed($0) } ?? (configs[name]?.disabled == true ? .off : .connecting)
            var text = L("verbindet …"), count: Int?, error = false
            switch state {
            case .off: text = L("aus")
            case .connecting: break
            case .connected(let n): text = L("verbunden"); count = n
            case .failed(let m): text = m; error = true
            }
            var row = MCPRow(name: name, enabled: configs[name].map { !$0.disabled } ?? (state != .off), statusText: text, toolCount: count,
                             isExternal: statuses[name]?.isExternal ?? configs[name]?.isExternal ?? false, isError: error,
                             isConnecting: state == .connecting)
            row.origin = origins["mcpServer/\(name)"]
            if let approved, file.rawServers[name] != nil, approved.status(.mcpServer, name).isWaiting {
                row.approval = ApprovalTexts.statusWaiting
                if statuses[name] == nil { // neu: läuft nicht, bis er bestätigt ist
                    row.statusText = ApprovalTexts.statusWaiting; row.isConnecting = false; row.toolCount = nil
                }
            }
            return row
        }
    }

    // MARK: Schreiben

    /// Liest frisch, ändert, speichert. Gibt eine Fehlermeldung oder nil zurück; bei ungültiger Datei wird nichts geschrieben.
    private func mutate(_ change: @escaping (inout MCPConfigFile) -> String?) async -> String? {
        var result: String?
        await chained { MCPConfigLock.withLock(self.fileURL) {
            guard var current = self.readFile() else { result = Self.invalidMessage; return }
            let before = current.rawServers
            if let message = change(&current) { result = message; return }
            let after = current.rawServers
            let touched = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
            // Vor dem Speichern: was bestätigt war (oder neu aus dem Reiter kommt), bleibt bestätigt; eine wartende Änderung von
            // außen wird durch Bearbeiten nicht mitbestätigt.
            let trusted = touched.filter { self.approved?.isTrusted(.mcpServer, $0) ?? false }
            do {
                try FileManager.default.createDirectory(at: self.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try current.save(to: self.fileURL)
                self.file = current
                // Genau das Geschriebene bestätigen, nicht was danach auf der Platte steht.
                for name in trusted { try self.approved?.approveWritten(.mcpServer, name, after[name].map(MCPServerSource.snapshot(of:))) }
            } catch {
                result = L("Nicht gespeichert: %@", error.localizedDescription)
            }
        } }
        await refresh()
        return result
    }

    private func chained(_ work: @escaping () -> Void) async {
        let previous = pending
        let task = Task { await previous?.value; work() }
        pending = task
        await task.value
    }

    public func setEnabled(_ name: String, _ on: Bool) async {
        _ = await mutate { $0.setDisabled(name, !on); return nil }
    }

    public func delete(_ name: String) async {
        _ = await mutate { $0.remove(name); return nil }
    }

    public func setToolEnabled(_ server: String, tool: String, _ on: Bool) async {
        _ = await mutate { $0.setToolDisabled(server, tool: tool, !on); return nil }
    }

    public func setAutoApprove(_ server: String, tool: String, _ on: Bool) async {
        _ = await mutate { $0.setAutoApprove(server, tool: tool, on); return nil }
    }

    public func save(_ draft: MCPServerDraft, replacing oldName: String?) async -> String? {
        let name = draft.name.trimmingCharacters(in: .whitespaces)
        let built = Self.config(from: draft)
        if name.isEmpty { return L("Name fehlt.") }
        guard case .success(let transport) = built else { if case .failure(let e) = built { return e.message }; return nil }
        return await mutate { current in
            let taken = Set(current.servers.map(\.name)).union(current.errors.keys)
            if name != oldName, taken.contains(name) { return L("Den Namen gibt es schon.") }
            if let oldName, current.errors[oldName] != nil || current.errors[name] != nil {
                return L("Der Eintrag ist fehlerhaft. Bitte in der Datei reparieren.")
            }
            // Der Schalter „aus“ bleibt beim Bearbeiten erhalten; die Tool-Auswahl kommt aus dem Entwurf.
            let old = oldName.flatMap { o in current.servers.first { $0.name == o } }
            if let oldName, oldName != name { current.remove(oldName) }
            current.upsert(.init(name: name, transport: transport, disabled: old?.disabled ?? false,
                                 disabledTools: draft.disabledTools, autoApprove: draft.autoApprove,
                                 tools: draft.allowList, prefix: draft.prefix))
            return nil
        }
    }

    // MARK: Testen, Entwürfe, Tools

    public func test(_ draft: MCPServerDraft) async -> String {
        switch Self.config(from: draft) {
        case .failure(let e): return e.message
        case .success(let transport):
            let r = await manager.test(.init(name: draft.name, transport: transport))
            return r.ok ? "\(r.message), \(r.ms) ms" : r.message
        }
    }

    /// Entwurf für „Bearbeiten“ aus dem letzten gültigen Stand (Platzhalter unverändert).
    public func draft(for name: String) -> MCPServerDraft? {
        guard let s = file.servers.first(where: { $0.name == name }) else { return nil }
        switch s.transport {
        case .stdio(let c, let a, let e):
            return .init(name: name, isHTTP: false, commandLine: Self.joinCommandLine([c] + a), url: "",
                         pairs: e.sorted { $0.key < $1.key }.map { .init(key: $0.key, value: $0.value) },
                         disabledTools: s.disabledTools, autoApprove: s.autoApprove, allowList: s.tools, prefix: s.prefix)
        case .http(let u, let h):
            return .init(name: name, isHTTP: true, commandLine: "", url: u,
                         pairs: h.sorted { $0.key < $1.key }.map { .init(key: $0.key, value: $0.value) },
                         disabledTools: s.disabledTools, autoApprove: s.autoApprove, allowList: s.tools, prefix: s.prefix)
        }
    }

    public func tools(of server: String) async -> [MCPToolRow] {
        let config = file.servers.first { $0.name == server }
        return await manager.tools(of: server).map {
            MCPToolRow(name: $0.name, enabled: config?.allows($0.name) ?? true,
                       autoApprove: config?.autoApprove.contains($0.name) ?? false)
        }
    }

    // MARK: Secrets

    /// Neues Blatt „Secret hinzufügen“: kein alter Fehler darin.
    public func clearSecretError() { secretError = nil }

    /// Wahr, wenn das Secret im Schlüsselbund liegt.
    @discardableResult
    public func setSecret(_ name: String, value: String) async -> Bool {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !value.isEmpty else { return false }
        guard Keychain.isSecretName(name) else {
            secretError = L("Name ungültig: nur Buchstaben, Ziffern und _, nicht mit einer Ziffer beginnen.")
            return false
        }
        defer { secretNames = secrets.names() }
        do { try secrets.set(name, value: value); secretError = nil; return true } catch { secretError = L("Schlüsselbund: nicht gespeichert."); return false }
    }

    public func deleteSecret(_ name: String) async {
        do { try secrets.delete(name); secretError = nil } catch { secretError = L("Schlüsselbund: nicht gelöscht.") }
        secretNames = secrets.names()
    }

    // MARK: Hilfen

    private struct DraftError: Error { let message: String }

    private static func config(from d: MCPServerDraft) -> Result<MCPServerConfig.Transport, DraftError> {
        let pairs = Dictionary(d.pairs.compactMap { p -> (String, String)? in
            let k = p.key.trimmingCharacters(in: .whitespaces)
            return k.isEmpty ? nil : (k, p.value)
        }, uniquingKeysWith: { $1 })
        if d.isHTTP {
            let u = d.url.trimmingCharacters(in: .whitespaces)
            if u.isEmpty { return .failure(.init(message: L("URL fehlt."))) }
            guard let parsed = URL(string: u), ["http", "https"].contains(parsed.scheme?.lowercased() ?? ""), parsed.host?.isEmpty == false
            else { return .failure(.init(message: L("URL ist ungültig."))) }
            return .success(.http(url: u, headers: pairs))
        }
        let parts = splitCommandLine(d.commandLine)
        guard let command = parts.first else { return .failure(.init(message: L("Befehl fehlt."))) }
        return .success(.stdio(command: command, args: Array(parts.dropFirst()), env: pairs))
    }

    /// Trennt an Leerzeichen; `"…"` oder `'…'` hält Teile mit Leerzeichen zusammen. Kein Backslash-Escape.
    public static func splitCommandLine(_ text: String) -> [String] {
        var out: [String] = [], current = "", quote: Character?, started = false
        for c in text {
            if let q = quote {
                if c == q { quote = nil } else { current.append(c) }
            } else if c == "\"" || c == "'" {
                quote = c; started = true
            } else if c.isWhitespace {
                if started { out.append(current); current = ""; started = false }
            } else {
                current.append(c); started = true
            }
        }
        if started { out.append(current) }
        return out
    }

    static func joinCommandLine(_ parts: [String]) -> String {
        parts.map { p in
            guard p.isEmpty || p.contains(where: { $0.isWhitespace || $0 == "\"" || $0 == "'" }) else { return p }
            return p.contains("\"") ? "'\(p)'" : "\"\(p)\""
        }.joined(separator: " ")
    }
}
