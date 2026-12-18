import Foundation
import Testing
@testable import LotseCore

/// Einstufung je Modus (Freiheit-Design A3).
struct ApprovalPolicyTests {
    enum Expect { case free, announce, confirm, judge }

    static func kind(_ r: Risk) -> Expect {
        switch r {
        case .free: .free
        case .announce: .announce
        case .confirm(let reason): reason.isEmpty ? .free : .confirm
        case .judge: .judge
        }
    }

    func check(_ a: ActionDescription, tainted: Bool = false, spoken: String = "", readOnly: Bool = false,
               _ e: Expect, sourceLocation: SourceLocation = #_sourceLocation) {
        check(a, .auto, tainted: tainted, spoken: spoken, readOnly: readOnly, e, sourceLocation: sourceLocation)
    }

    func check(_ a: ActionDescription, _ level: ApprovalLevel, tainted: Bool = false, spoken: String = "", readOnly: Bool = false,
               _ e: Expect, sourceLocation: SourceLocation = #_sourceLocation) {
        let r = ApprovalPolicy(approvals: ApprovalSettings(level: level)).risk(for: a, tainted: tainted, spoken: spoken, readOnly: readOnly)
        #expect(Self.kind(r) == e, "\(level) \(a) -> \(r)", sourceLocation: sourceLocation)
    }

    static let mcp = ActionDescription(kind: .mcp, summary: "s")
    static let mcpAlways = ActionDescription(kind: .mcp, summary: "s", mcpAutoApproved: true)
    static func url(_ u: String) -> ActionDescription { ActionDescription(kind: .openURL, summary: "s", url: u) }
    static let remember = ActionDescription(kind: .remember, summary: "s", text: "Mag Dunkelmodus")
    static func script(_ c: ToolConfirm) -> ActionDescription { ActionDescription(kind: .script, summary: "s", scriptConfirm: c) }

    @Test func autoIsTheDefault() {
        #expect(ApprovalSettings().level == .auto && ApprovalSettings().judge == nil)
        #expect(ApprovalPolicy().level == .auto)
    }

    @Test func autoFreeAndAnnounced() {
        for kind in [ActionKind.look, .skill, .invalid] { check(ActionDescription(kind: kind, summary: "s"), .free) }
        for kind in [ActionKind.openApp, .save, .watch] {
            check(ActionDescription(kind: kind, summary: "s"), .announce)
            check(ActionDescription(kind: kind, summary: "s"), tainted: true, .announce)  // geht nicht nach draußen
        }
        check(Self.mcpAlways, .free)
        check(Self.mcpAlways, tainted: true, .free)  // „Ja, immer“ gilt in jedem Zug
        check(Self.mcp, readOnly: true, .free)  // lesen braucht keinen Prüfer
        check(Self.url("https://a.b"), spoken: "öffne a.b", .announce)
        check(Self.script(.never), .free)
        check(Self.script(.announce), .announce)
    }

    @Test func autoAsksTheJudgeBeforeForeignContent() {
        check(Self.mcp, .judge)
        check(Self.url("https://evil.com/"), spoken: "öffne a.b", .judge)
        check(Self.remember, .judge)
        check(Self.script(.ask), .judge)
    }

    /// Nach Fremdinhalt fragt alles, was nach draußen geht, ohne Prüfer – auch genannte Adressen. Lesende MCP-Werkzeuge
    /// (`readOnlyHint`) bleiben frei: Argumente gehen nur an einen bestätigten Server.
    @Test func autoAsksAfterForeignContentForEverythingGoingOutside() {
        for a in [Self.mcp, Self.url("https://a.b"), Self.remember, Self.script(.ask), Self.script(.announce), Self.script(.never)] {
            check(a, tainted: true, spoken: "öffne a.b", .confirm)
        }
        check(Self.mcp, tainted: true, readOnly: true, .free)
        check(Self.mcp, readOnly: true, .free)
        #expect(ApprovalPolicy.goesOutside(.mcp) && ApprovalPolicy.goesOutside(.script) && ApprovalPolicy.goesOutside(.openURL)
                && ApprovalPolicy.goesOutside(.remember))
        #expect(!ApprovalPolicy.goesOutside(.openApp) && !ApprovalPolicy.goesOutside(.save) && !ApprovalPolicy.goesOutside(.watch))
    }

    @Test func openURLNeedsSpokenHost() {
        check(Self.url("https://github.com/x?y=1"), spoken: "Öffne github.com bitte", .announce)
        check(Self.url("https://www.github.com/"), spoken: "öffne GitHub.com.", .announce)
        check(Self.url("https://github.com/"), spoken: "öffne https://github.com/example", .announce)
        check(Self.url("https://evil.com/"), spoken: "öffne notevil.com", .judge)
        check(Self.url("https://evil.com/"), spoken: "öffne github.com", .judge)
        check(Self.url("https://evil.com/"), .judge)  // kein gesprochener Text
        check(Self.url("https://github.com/"), tainted: true, spoken: "öffne github.com", .confirm)
    }

    /// „Alles fragen“: jede Aktion mit Wirkung fragt, auch das Öffnen einer App; frei bleiben Lesen, „Ja, immer“ und
    /// lesende Skript-Tools vor Fremdinhalt.
    @Test func askAllAsksForEverythingWithAnEffect() {
        for kind in [ActionKind.look, .skill, .invalid] { check(ActionDescription(kind: kind, summary: "s"), .askAll, .free) }
        for kind in [ActionKind.openApp, .save, .watch] { check(ActionDescription(kind: kind, summary: "s"), .askAll, .confirm) }
        check(Self.url("https://a.b"), .askAll, spoken: "öffne a.b", .confirm)
        check(Self.mcp, .askAll, readOnly: true, .confirm)
        check(Self.mcpAlways, .askAll, .free)
        check(Self.remember, .askAll, .confirm)
        check(Self.script(.never), .askAll, .confirm)
        check(Self.script(.never), .askAll, readOnly: true, .free)
        check(Self.script(.never), .askAll, tainted: true, readOnly: true, .confirm)
        #expect(ApprovalPolicy(approvals: ApprovalSettings(level: .askAll)).risk(for: Self.mcp, tainted: true)
            == .confirm(reason: "Geht nach draußen, nachdem Fremdinhalt gelesen wurde"))
        #expect(ApprovalPolicy(approvals: ApprovalSettings(level: .askAll)).risk(for: Self.mcp, tainted: false)
            == .confirm(reason: "MCP-Tool ohne Freigabe"))
        #expect(ApprovalPolicy(approvals: ApprovalSettings(level: .askAll)).risk(for: ActionDescription(kind: .openApp, summary: "s"), tainted: false)
            == .confirm(reason: "Modus „Alles fragen“"))
    }

    /// „Bypass“: alles, was nicht frei ist, wird nur angekündigt – auch nach Fremdinhalt, nie der Prüfer.
    @Test func bypassAnnouncesEverything() {
        for a in [Self.mcp, Self.url("https://evil.com"), Self.remember, Self.script(.ask), ActionDescription(kind: .openApp, summary: "s")] {
            check(a, .bypass, .announce)
            check(a, .bypass, tainted: true, .announce)
        }
        check(ActionDescription(kind: .look, summary: "s"), .bypass, .free)
        check(Self.mcpAlways, .bypass, .free)
        check(Self.script(.never), .bypass, .free)
        #expect(ApprovalPolicy(approvals: ApprovalSettings(level: .bypass)).onAuto.level == .auto)
    }

    /// Migration: `normal` → Auto, `noQuestions` und `unrestricted` → Bypass; alte Kategorien werden übergangen.
    @Test func oldSettingsMigrate() throws {
        func load(_ raw: String) throws -> ApprovalSettings { try JSONDecoder().decode(ApprovalSettings.self, from: Data(raw.utf8)) }
        #expect(try load(#"{"level":"normal","categories":{"mcp":"announce","upload":"ask","openURL":"ask"}}"#) == ApprovalSettings(level: .auto))
        #expect(try load(#"{"level":"noQuestions"}"#).level == .bypass)
        #expect(try load(#"{"level":"unrestricted"}"#).level == .bypass)
        #expect(try load(#"{"level":"ask","judge":{"provider":"ollama","id":"klein"}}"#) == ApprovalSettings(level: .askAll, judge: .ollama("klein")))
        #expect(try load("{}") == ApprovalSettings())
        #expect(throws: DecodingError.self) { try load(#"{"level":"irgendwas"}"#) }
        let written = try #require(String(data: try JSONEncoder().encode(try load(#"{"level":"normal","categories":{"mcp":"announce"}}"#)), encoding: .utf8))
        #expect(written == #"{"level":"auto"}"#)
    }

    // MARK: Shell (Freiheit-Design B2)

    static func shell(network: Bool = false, write: Bool = false) -> ActionDescription {
        ActionDescription(kind: .shell, summary: "s", shell: ShellAccess(network: network, write: write), readOnly: !network && !write)
    }

    /// Rein: frei in jedem Modus, auch nach Fremdinhalt. Schreiben: angekündigt (Alles fragen: fragt). Netz: vor Fremdinhalt
    /// angekündigt, danach fragt Auto ohne Prüfer; Bypass kündigt nur an. Nie der Prüfer.
    @Test func shellTable() {
        for tainted in [false, true] {
            for level in ApprovalLevel.allCases { check(Self.shell(), level, tainted: tainted, .free) }
            check(Self.shell(write: true), .auto, tainted: tainted, .announce)
            check(Self.shell(write: true), .bypass, tainted: tainted, .announce)
            check(Self.shell(write: true), .askAll, tainted: tainted, .confirm)
            check(Self.shell(network: true), .askAll, tainted: tainted, .confirm)
            check(Self.shell(network: true), .bypass, tainted: tainted, .announce)
        }
        check(Self.shell(network: true), .auto, tainted: false, .announce)
        check(Self.shell(network: true), .auto, tainted: true, .confirm)
        check(Self.shell(network: true, write: true), .auto, tainted: true, .confirm)
        #expect(ApprovalPolicy.goesOutside(Self.shell(network: true)) && !ApprovalPolicy.goesOutside(Self.shell(write: true)))
        let r = ApprovalPolicy().risk(for: Self.shell(network: true), tainted: true)
        #expect(r == .confirm(reason: L("Befehl mit Internet, nachdem Fremdinhalt gelesen wurde")))
        // Ohne Angabe gilt das Strengste (Netz und Schreiben).
        check(ActionDescription(kind: .shell, summary: "s"), .auto, tainted: true, .confirm)
    }
}
