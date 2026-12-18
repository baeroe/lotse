import Foundation

/// Namen der MCP-Werkzeuge im Modell (Toolkit-Design, „MCP“), gleich für `MCPManager` und die Attrappe im Prüfstand.
/// Server in Namensreihenfolge, Werkzeuge in der Reihenfolge des Servers; nur, was `MCPServerConfig.allows`. Name
/// `<server>_<tool>` (Standard) bzw. ohne Präfix das Werkzeug selbst; nur `[A-Za-z0-9_-]`, höchstens 64 Zeichen. Ist der Name
/// schon vergeben (ein früheres Werkzeug oder `taken`, z. B. eingebaute), bekommt das spätere Werkzeug den Präfix, und ist
/// auch der vergeben, ein stabiles Hash-Suffix; sonst fällt es weg. Vergebene Namen bleiben stabil (`previous`).
public enum MCPToolNames {
    public struct Exposed: Equatable, Sendable {
        public var name: String
        public var server: String
        /// Originalname beim Server.
        public var tool: String
        public var spec: ToolSpec
    }

    public static let maxLength = 64

    /// `previous`: Namen der letzten Vergabe (`key(server, tool)` → Name). Wer schon einen Namen hat, behält ihn, solange er
    /// nicht mit `taken` kollidiert; ein später verbundener Server benennt also nichts um, sein Werkzeug bekommt den Präfix.
    public static func expose(_ servers: [(config: MCPServerConfig, tools: [ToolSpec])], avoiding taken: Set<String> = [],
                              previous: [String: String] = [:]) -> [Exposed] {
        let entries = servers.sorted(by: { $0.config.name < $1.config.name }).filter { !$0.config.disabled }
            .flatMap { s in s.tools.filter { s.config.allows($0.name) }.map { (config: s.config, tool: $0) } }
        var seen = taken
        var names = [String?](repeating: nil, count: entries.count)
        for (i, e) in entries.enumerated() {
            if let old = previous[key(e.config.name, e.tool.name)], candidates(e.config, e.tool).contains(old), !seen.contains(old) {
                names[i] = old
                seen.insert(old)
            }
        }
        for (i, e) in entries.enumerated() where names[i] == nil {
            guard let name = candidates(e.config, e.tool).first(where: { !seen.contains($0) }) else { continue }
            names[i] = name
            seen.insert(name)
        }
        return entries.indices.compactMap { i in
            guard let name = names[i] else { return nil }
            var spec = entries[i].tool
            spec.name = name
            return Exposed(name: name, server: entries[i].config.name, tool: entries[i].tool.name, spec: spec)
        }
    }

    /// Schlüssel für `previous`.
    public static func key(_ server: String, _ tool: String) -> String { server + "/" + tool }

    /// Mögliche Namen in Reihenfolge: ohne Präfix der Werkzeugname, dann `<server>_<tool>`, dann mit Hash-Suffix.
    static func candidates(_ config: MCPServerConfig, _ t: ToolSpec) -> [String] {
        let prefixed = sanitize("\(config.name)_\(t.name)")
        var out = config.prefix ? [] : [String(sanitize(t.name).prefix(maxLength))]
        out.append(String(prefixed.prefix(maxLength)))
        let hash = SHA256.hex(Data("\(config.name)/\(t.name)".utf8)).prefix(4)
        out.append(String(prefixed.prefix(maxLength - 5)) + "_" + hash)
        return out
    }

    static func sanitize(_ s: String) -> String {
        String(s.unicodeScalars.map {
            $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || $0 == "_" || $0 == "-") ? Character($0) : "_"
        })
    }
}
