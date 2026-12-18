import Foundation

public struct MCPServerConfig: Equatable, Sendable, CustomStringConvertible {
    public var description: String { "MCPServerConfig(\(name), \(transport))" }
    public enum Transport: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        case stdio(command: String, args: [String], env: [String: String])
        case http(url: String, headers: [String: String])

        /// Aufgelöste Werte können Geheimnisse sein: nie ausgeben.
        public var description: String {
            switch self {
            case .stdio(let c, let a, let e): "stdio(command: \(c), args: <\(a.count)>, env: \(e.keys.sorted()) <redacted>)"
            case .http(_, let h): "http(url: <redacted>, headers: \(h.keys.sorted()) <redacted>)"
            }
        }
        public var debugDescription: String { description }
    }
    public var name: String
    public var transport: Transport
    public var disabled: Bool
    public var disabledTools: [String]
    public var autoApprove: [String]
    /// Erlaubnisliste (Originalnamen): nur diese Werkzeuge sind an; nil = alle (abzüglich `disabledTools`).
    public var tools: [String]?
    /// Servername vor dem Werkzeugnamen (`<server>_<tool>`, Standard). Aus bei Gateways, deren Namen schon Präfixe tragen;
    /// bei einer Kollision bekommt das spätere Werkzeug den Präfix trotzdem (`MCPToolNames`).
    public var prefix: Bool

    public init(name: String, transport: Transport, disabled: Bool = false, disabledTools: [String] = [], autoApprove: [String] = [],
                tools: [String]? = nil, prefix: Bool = true) {
        self.name = name; self.transport = transport; self.disabled = disabled
        self.disabledTools = disabledTools; self.autoApprove = autoApprove; self.tools = tools; self.prefix = prefix
    }

    /// Werkzeug an: auf der Erlaubnisliste (falls es eine gibt) und nicht abgeschaltet.
    public func allows(_ tool: String) -> Bool { !disabledTools.contains(tool) && (tools?.contains(tool) ?? true) }

    /// http und Host nicht Loopback (auch ein nicht lesbarer Host gilt als extern).
    public var isExternal: Bool {
        guard case .http(let url, _) = transport else { return false }
        // Backslash oder Userinfo (`@` im Authority-Teil) machen den Host mehrdeutig: im Zweifel extern.
        let authority = url.drop(while: { $0 != ":" }).dropFirst(3).prefix(while: { !"/?#".contains($0) })
        if url.contains("\\") || authority.contains("@") { return true }
        let host = URL(string: url)?.host?.lowercased()
        return !["127.0.0.1", "localhost", "::1"].contains(host ?? "")
    }
}

/// Hält das rohe JSON; Änderungen betreffen nur bekannte Schlüssel, alles andere bleibt beim Speichern erhalten.
public struct MCPConfigFile: Equatable, Sendable {
    public private(set) var servers: [MCPServerConfig] = []
    public private(set) var errors: [String: String] = [:]
    private var raw: [String: JSONValue]

    public static let empty = MCPConfigFile(raw: ["mcpServers": .object([:])])

    private init(raw: [String: JSONValue]) { self.raw = raw; refresh() }

    public static func parse(_ data: Data) throws -> MCPConfigFile {
        guard case .object(let root) = try JSONValue.parse(data) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Wurzel ist kein Objekt."))
        }
        return MCPConfigFile(raw: root)
    }

    public func encoded() throws -> Data { try JSONValue.object(raw).encoded(pretty: true) }

    /// Atomar ersetzen. Die Datei kann Geheimnisse enthalten: die Zwischendatei hat von Anfang an die Rechte der
    /// bisherigen Datei (neu: 0600), damit sie nie kurz für andere lesbar ist. Ein Symlink bleibt erhalten, geschrieben wird ins Ziel.
    public func save(to link: URL) throws {
        let url = link.resolvingSymlinksInPath()
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let regular = attrs?[.type] as? FileAttributeType == .typeRegular
        let mode = mode_t(regular ? (attrs?[.posixPermissions] as? NSNumber)?.uint16Value ?? 0o600 : 0o600)
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            guard fchmod(fd, mode) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            try handle.write(contentsOf: encoded())
            try handle.close()
            guard rename(tmp.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            unlink(tmp.path)
            throw error
        }
    }

    public mutating func upsert(_ s: MCPServerConfig) {
        guard editable(s.name) else { return }
        edit(s.name) { e in
            for k in ["command", "args", "env", "url", "headers"] { e[k] = nil }
            switch s.transport {
            case .stdio(let command, let args, let env):
                e["command"] = .string(command)
                if !args.isEmpty { e["args"] = .array(args.map(JSONValue.string)) }
                if !env.isEmpty { e["env"] = .object(env.mapValues(JSONValue.string)) }
            case .http(let url, let headers):
                e["url"] = .string(url)
                if !headers.isEmpty { e["headers"] = .object(headers.mapValues(JSONValue.string)) }
            }
            e["disabled"] = s.disabled ? .bool(true) : nil
            e["disabledTools"] = s.disabledTools.isEmpty ? nil : .array(s.disabledTools.map(JSONValue.string))
            e["autoApprove"] = s.autoApprove.isEmpty ? nil : .array(s.autoApprove.map(JSONValue.string))
            e["tools"] = s.tools.map { .array($0.map(JSONValue.string)) }
            e["prefix"] = s.prefix ? nil : .bool(false)
        }
    }

    /// Die Einträge unter `mcpServers` roh, wie sie in der Datei stehen (auch fehlerhafte).
    public var rawServers: [String: JSONValue] { raw["mcpServers"]?.objectValue ?? [:] }

    /// Setzt einen Eintrag roh (nil entfernt ihn); für den bestätigten Stand.
    public mutating func setRaw(_ name: String, _ value: JSONValue?) {
        var m = rawServers
        m[name] = value
        raw["mcpServers"] = .object(m)
        refresh()
    }

    public mutating func remove(_ name: String) {
        var m = raw["mcpServers"]?.objectValue ?? [:]
        m[name] = nil
        raw["mcpServers"] = .object(m)
        refresh()
    }

    public mutating func setDisabled(_ name: String, _ value: Bool) {
        guard has(name) else { return }
        edit(name) { $0["disabled"] = value ? .bool(true) : nil }
    }

    public mutating func setToolDisabled(_ name: String, tool: String, _ value: Bool) { toggle(name, "disabledTools", tool, value) }
    public mutating func setAutoApprove(_ name: String, tool: String, _ value: Bool) { toggle(name, "autoApprove", tool, value) }

    /// Einträge mit Fehler bleiben unangetastet, damit nichts verloren geht, was wir nicht darstellen können.
    private func editable(_ name: String) -> Bool { errors[name] == nil }
    private func has(_ name: String) -> Bool { raw["mcpServers"]?.objectValue?[name] != nil && editable(name) }

    private mutating func toggle(_ name: String, _ key: String, _ tool: String, _ on: Bool) {
        guard has(name) else { return }
        edit(name) { e in
            var list = (e[key]?.arrayValue ?? []).compactMap(\.stringValue)
            list.removeAll { $0 == tool }
            if on { list.append(tool) }
            e[key] = list.isEmpty ? nil : .array(list.map(JSONValue.string))
        }
    }

    private mutating func edit(_ name: String, _ change: (inout [String: JSONValue]) -> Void) {
        var m = raw["mcpServers"]?.objectValue ?? [:]
        var e = m[name]?.objectValue ?? [:]
        change(&e)
        m[name] = .object(e)
        raw["mcpServers"] = .object(m)
        refresh()
    }

    private mutating func refresh() {
        servers = []; errors = [:]
        for (name, value) in (raw["mcpServers"]?.objectValue ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard let e = value.objectValue else { errors[name] = L("Eintrag ist kein Objekt."); continue }
            do {
                func strings(_ k: String) throws -> [String] {
                    guard let v = e[k] else { return [] }
                    guard let a = v.arrayValue, a.allSatisfy({ $0.stringValue != nil }) else { throw EntryError(L("%@ muss eine Liste aus Text sein.", k)) }
                    return a.compactMap(\.stringValue)
                }
                func map(_ k: String) throws -> [String: String] {
                    guard let v = e[k] else { return [:] }
                    guard let o = v.objectValue, o.values.allSatisfy({ $0.stringValue != nil }) else { throw EntryError(L("%@ muss Text-Werte enthalten.", k)) }
                    return o.compactMapValues(\.stringValue)
                }
                func text(_ k: String) throws -> String? {
                    guard let v = e[k] else { return nil }
                    guard let t = v.stringValue else { throw EntryError(L("%@ muss Text sein.", k)) }
                    return t
                }
                func flag(_ k: String, _ fallback: Bool) throws -> Bool {
                    guard let v = e[k] else { return fallback }
                    guard let b = v.boolValue else { throw EntryError(L("%@ muss true oder false sein.", k)) }
                    return b
                }
                let disabled = try flag("disabled", false)
                let prefix = try flag("prefix", true)
                let tools = e["tools"] == nil ? nil : try strings("tools")
                let transport: MCPServerConfig.Transport
                switch (try text("command"), try text("url")) {
                case (.some, .some): throw EntryError(L("Entweder command oder url, nicht beides."))
                case (nil, nil): throw EntryError(L("command oder url fehlt."))
                case (let c?, nil): transport = .stdio(command: c, args: try strings("args"), env: try map("env"))
                case (nil, let u?): transport = .http(url: u, headers: try map("headers"))
                }
                // Fehlerhafte Einträge landen nicht in `servers`: der Server startet nicht (fail closed).
                servers.append(.init(name: name, transport: transport, disabled: disabled,
                                     disabledTools: try strings("disabledTools"), autoApprove: try strings("autoApprove"),
                                     tools: tools, prefix: prefix))
            } catch let err as EntryError { errors[name] = err.message } catch {}
        }
    }
    private struct EntryError: Error { let message: String; init(_ m: String) { message = m } }
}

extension MCPConfigFile {
    /// Was davon wirksam ist (bestätigter Stand): unveränderte Einträge wie in der Datei, geänderte als bestätigte Kopie, über
    /// die gelegt wird, was die Datei zusätzlich abschaltet (`MCPServerSource.strict`: Abschalten wirkt sofort, Einschalten erst
    /// nach Bestätigung), neue und unbestätigte gar nicht.
    public func effective(_ approved: ApprovedState) -> MCPConfigFile {
        var out = self
        for (name, entry) in rawServers {
            if approved.approvedHash(.mcpServer, name) == MCPServerSource.snapshot(of: entry).hash { continue }
            if let copy = approved.approvedSnapshot(.mcpServer, name), let confirmed = MCPServerSource.entry(copy) {
                out.setRaw(name, MCPServerSource.strict(confirmed, disk: entry))
            } else {
                out.setRaw(name, nil)
            }
        }
        return out
    }
}
