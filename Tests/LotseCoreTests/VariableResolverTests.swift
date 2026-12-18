import Testing
@testable import LotseCore

@Suite struct VariableResolverTests {
    func r(_ d: [String: String]) -> VariableResolver { VariableResolver(lookups: [{ d[$0] }]) }

    @Test func substitutes() throws {
        let x = r(["A": "1", "B": "2", "TOKEN": "t"])
        #expect(try x.resolve("${A}") == "1")
        #expect(try x.resolve("Bearer ${TOKEN}") == "Bearer t")
        #expect(try x.resolve("${A}-${B}") == "1-2")
    }

    @Test func missingThrows() {
        #expect(throws: VariableError.missing("X")) { try r([:]).resolve("a ${X}") }
    }

    @Test func malformedStaysLiteral() throws {
        let x = r(["A": "1"])
        for s in ["$A", "${}", "${A"] { #expect(try x.resolve(s) == s) }
    }

    @Test func noRecursion() throws {
        #expect(try r(["A": "${B}", "B": "x"]).resolve("${A}") == "${B}")
    }

    @Test func firstLookupWins() throws {
        let x = VariableResolver(lookups: [{ $0 == "A" ? "one" : nil }, { _ in "two" }])
        #expect(try x.resolve("${A}") == "one")
        #expect(try x.resolve("${B}") == "two")
    }

    @Test func configFields() throws {
        let x = r(["V": "v"])
        let s = MCPServerConfig(name: "s", transport: .stdio(command: "${V}", args: ["${V}"], env: ["${V}": "${V}"]))
        #expect(try x.resolve(s).transport == .stdio(command: "${V}", args: ["v"], env: ["${V}": "v"]))
        let h = MCPServerConfig(name: "h", transport: .http(url: "http://${V}", headers: ["${V}": "${V}"]))
        #expect(try x.resolve(h).transport == .http(url: "http://v", headers: ["${V}": "v"]))
    }

    @Test func noEscapeSyntax() {
        #expect(throws: VariableError.missing("X")) { try r([:]).resolve("$${X}") }
    }
}
