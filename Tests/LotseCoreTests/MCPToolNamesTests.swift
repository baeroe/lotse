import Foundation
import Testing
@testable import LotseCore

/// Namen der MCP-Werkzeuge im Modell (Toolkit-Design, „MCP“): Präfix, Erlaubnisliste, Kollisionen.
struct MCPToolNamesTests {
    func spec(_ n: String, readOnly: Bool = false) -> ToolSpec { ToolSpec(name: n, description: "", parameters: .object([:]), readOnly: readOnly) }
    func server(_ name: String, prefix: Bool = true, tools: [String]? = nil, disabledTools: [String] = [], disabled: Bool = false)
        -> MCPServerConfig {
        MCPServerConfig(name: name, transport: .stdio(command: "x", args: [], env: [:]), disabled: disabled, disabledTools: disabledTools,
                        tools: tools, prefix: prefix)
    }

    @Test func prefixByDefault() {
        let e = MCPToolNames.expose([(server("tracker"), [spec("search"), spec("do.it")])])
        #expect(e.map(\.name) == ["tracker_search", "tracker_do_it"])
        #expect(e.map(\.tool) == ["search", "do.it"] && e.allSatisfy { $0.server == "tracker" })
    }

    @Test func withoutPrefixTheExportNameStays() {
        let e = MCPToolNames.expose([(server("gateway", prefix: false), [spec("tracker_search", readOnly: true)])])
        #expect(e.map(\.name) == ["tracker_search"] && e.first?.spec.readOnly == true)
    }

    /// Kollision: das spätere Werkzeug bekommt den Präfix – gegenüber festen Namen und gegenüber früheren Servern.
    @Test func laterToolGetsThePrefixOnCollision() {
        let e = MCPToolNames.expose([
            (server("b", prefix: false), [spec("search"), spec("open")]),
            (server("a", prefix: false), [spec("search")]),
        ], avoiding: ["open"])
        #expect(e.map(\.name) == ["search", "b_search", "b_open"])
        #expect(e.map(\.server) == ["a", "b", "b"])
    }

    /// Schon vergebene Namen bleiben: ein später dazukommender Server (vorn in der Sortierung) bekommt den Präfix.
    @Test func previousNamesStayStable() {
        let b = (server("b", prefix: false), [spec("search")])
        let first = MCPToolNames.expose([b])
        #expect(first.map(\.name) == ["search"])
        let previous = Dictionary(uniqueKeysWithValues: first.map { (MCPToolNames.key($0.server, $0.tool), $0.name) })
        let both = MCPToolNames.expose([(server("a", prefix: false), [spec("search")]), b], previous: previous)
        #expect(both.map(\.name) == ["a_search", "search"] && both.map(\.server) == ["a", "b"])
        // Ohne frühere Vergabe gewinnt die Sortierung; ein fester Name schlägt einen früheren.
        #expect(MCPToolNames.expose([(server("a", prefix: false), [spec("search")]), b]).map(\.name) == ["search", "b_search"])
        #expect(MCPToolNames.expose([b], avoiding: ["search"], previous: previous).map(\.name) == ["b_search"])
        // Ein früherer Name, der nach einer Präfix-Änderung kein Kandidat mehr ist, gilt nicht.
        #expect(MCPToolNames.expose([(server("b"), [spec("search")])], previous: previous).map(\.name) == ["b_search"])
    }

    @Test func allowListAndSwitches() {
        let e = MCPToolNames.expose([
            (server("gw", tools: ["a", "c"], disabledTools: ["c"]), [spec("a"), spec("b"), spec("c")]),
            (server("off", disabled: true), [spec("x")]),
        ])
        #expect(e.map(\.name) == ["gw_a"])
    }

    /// Über 64 Zeichen gekürzt; ist der gekürzte Name vergeben, ein stabiles Hash-Suffix (wie bisher in `MCPManager`).
    @Test func longNamesAreCutAndHashedOnCollision() {
        let long = String(repeating: "t", count: 100)
        let e = MCPToolNames.expose([(server("s"), [spec(long), spec(long + "x")])])
        #expect(e.count == 2 && e.allSatisfy { $0.name.count == 64 })
        #expect(e[0].name == String("s_\(long)".prefix(64)))
        #expect(e[1].name.hasPrefix(String("s_\(long)".prefix(59)) + "_") && e[1].name != e[0].name)
        #expect(MCPToolNames.expose([(server("s"), [spec(long), spec(long + "x")])]) == e)
    }
}
