import Foundation

public enum VariableError: Error, Equatable { case missing(String) }

/// Ersetzt `${NAME}` einmalig (Werte werden nicht erneut aufgelöst). Wirft nie den Wert, nur den Namen.
public struct VariableResolver: Sendable {
    private let lookups: [@Sendable (String) -> String?]

    public init(lookups: [@Sendable (String) -> String?]) { self.lookups = lookups }

    public func resolve(_ text: String) throws -> String {
        var ignored: [String] = []
        return try resolve(text, substituted: &ignored)
    }

    /// Wie `resolve`, sammelt aber die eingesetzten Werte (nur im Speicher, zum Schwärzen von Meldungen).
    func resolve(_ text: String, substituted: inout [String]) throws -> String {
        var out = ""
        var rest = Substring(text)
        while let open = rest.range(of: "${") {
            out += rest[..<open.lowerBound]
            let after = rest[open.upperBound...]
            guard let close = after.firstIndex(of: "}"), close != after.startIndex else {
                out += "${"; rest = after; continue   // "${A" und "${}" bleiben wörtlich
            }
            let name = String(after[..<close])
            guard let value = lookups.lazy.compactMap({ $0(name) }).first else { throw VariableError.missing(name) }
            out += value
            substituted.append(value)
            rest = after[after.index(after: close)...]
        }
        return out + rest
    }

    /// Wirkt auf args, env-Werte, url und headers-Werte; nicht auf command und Schlüssel.
    public func resolve(_ config: MCPServerConfig) throws -> MCPServerConfig {
        try resolveCollecting(config).config
    }

    /// Aufgelöste Config plus die für `${…}` eingesetzten Werte. Die Werte sind Geheimnisse: nie ausgeben.
    public func resolveCollecting(_ config: MCPServerConfig) throws -> (config: MCPServerConfig, substituted: [String]) {
        var used: [String] = []
        func r(_ t: String) throws -> String { try resolve(t, substituted: &used) }
        var c = config
        switch config.transport {
        case .stdio(let command, let args, let env):
            c.transport = .stdio(command: command, args: try args.map(r), env: try env.mapValues(r))
        case .http(let url, let headers):
            c.transport = .http(url: try r(url), headers: try headers.mapValues(r))
        }
        return (c, used)
    }
}
