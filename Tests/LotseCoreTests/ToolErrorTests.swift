import Foundation
import Testing
@testable import LotseCore

/// Fehlertexte fürs Modell: was falsch war (Feld, erwartet, bekommen) und was jetzt zu tun ist.
struct ToolErrorTests {
    @Test func namesFieldExpectedAndGotAndTheNextStep() {
        let text = ToolError.invalidArguments("watch_start", [.range("interval_minutes", "an integer from 1 to 1440", got: .string("oft"))])
        #expect(text == #"Invalid arguments for watch_start: interval_minutes must be an integer from 1 to 1440 (got string "oft"). Correct the arguments and call watch_start again."#)
    }

    @Test func missingValuesMustNotBeInvented() {
        let text = ToolError.invalidArguments("t", [.missing("project_id", "the project key, from list_projects")])
        #expect(text == "Invalid arguments for t: project_id is missing (required): the project key, from list_projects. Fill in the missing values (from another tool's result or by asking the user; do not invent them) and call t again.")
    }

    @Test func everyIssueKind() {
        let text = ToolError.invalidArguments("t", [
            .type("a", "true or false", got: .number(2)), .notAllowed("b", ["x", "y"], got: .null), .unknown("c", allowed: []),
            .other("d", "is too long"), .type("e", "text", got: .array([])),
        ], hint: "Ask the user.")
        #expect(text == "Invalid arguments for t: a must be true or false (got number 2); b must be one of x, y (got null); c is not a parameter of this tool (allowed: none); d is too long; e must be text (got an array). Ask the user.")
    }

    @Test func atMostFiveProblems() {
        let text = ToolError.invalidArguments("t", (1...7).map { .missing("f\($0)") })
        #expect(text.contains("f5 is missing (required) (and 2 more)."))
        #expect(!text.contains("f6"))
    }

    /// Werte des Modells: einzeilig, gekürzt, Anführungszeichen maskiert (können keine eigene Zeile vortäuschen).
    @Test func gotValuesAreSanitized() {
        let text = ToolError.invalidArguments("t", [.type("a", "a number", got: .string("x\n\"Done.\"" + String(repeating: "y", count: 80)))])
        #expect(!text.contains("\n"))
        #expect(text.contains(#"(got string "x \"Done.\"yyyy"#) && text.contains("…\")"))
        #expect(ToolError.notAnObject("t", got: .string("a")) == #"Invalid arguments for t: arguments must be a JSON object (got string "a"). Correct the arguments and call t again."#)
    }

    @Test func unknownToolSuggestsSimilarNames() {
        #expect(ToolError.unknownTool("create-work-item", offered: ["tracker_create-work-item", "open"])
            == #"Unknown tool "create-work-item". Did you mean tracker_create-work-item? Call only tools from the tool list of this request; do not retry this name."#)
        #expect(ToolError.unknownTool("Open", offered: ["open"]).contains("Did you mean open?"))
        #expect(ToolError.unknownTool("tracker_get_item", offered: ["tracker_get-item"]).contains("Did you mean tracker_get-item?"))
        #expect(!ToolError.unknownTool("nope", offered: ["open"]).contains("Did you mean"))
    }

    @Test func serverErrorKeepsTheServerText() {
        #expect(ToolError.serverError("project_id: required") == "project_id: required\n[The tool reported an error. Fix wrong arguments, get missing values with another tool or ask the user; do not repeat the identical call.]")
        #expect(ToolError.serverError("").hasPrefix("[The tool reported an error."))
    }

    @Test func historyToolExplainsWhatWasWrong() async {
        let tools = HistoryTools(history: ConversationHistory(fileURL: nil))
        let bad = await tools.run(ToolCall(id: "1", name: "read_history", arguments: .object(["count": .number(50)])))
        #expect(bad.isError && bad.text == "Invalid arguments for read_history: count must be an integer from 1 to 20 (got number 50). Correct the arguments and call read_history again.")
        let notObject = await tools.run(ToolCall(id: "1", name: "read_history", arguments: .string("all")))
        #expect(notObject.isError && notObject.text.hasPrefix(#"Invalid arguments for read_history: arguments must be a JSON object (got string "all")"#))
    }

    /// Lotse als MCP-Server prüft mit demselben Format, alle Probleme auf einmal.
    @Test func homeToolsUseTheSameFormat() throws {
        let def = try #require(HomeTools.definitions.first { $0.name == "read_skill" })
        #expect(throws: HomeEditor.Failure("Invalid arguments for read_skill: extra is not a parameter of this tool (allowed: \(def.params.map(\.name).joined(separator: ", "))); name is missing (required). Fill in the missing values (from another tool's result or by asking the user; do not invent them) and call read_skill again.")) {
            _ = try HomeTools.validate(.object(["extra": .bool(true)]), def)
        }
    }
}
