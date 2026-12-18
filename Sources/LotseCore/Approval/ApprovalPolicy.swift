import Foundation

public enum Risk: Equatable, Sendable {
    case free, announce, confirm(reason: String)
    /// „Auto“: der Prüfer entscheidet (`allow` → nur ankündigen, `ask` → Rückfrage mit seinem Grund).
    case judge
}

/// Feste Einstufung je Modus (Freiheit-Design A3). Das Modell hat darauf keinen Einfluss; ob ein Zug Fremdes gelesen hat
/// (`tainted`), weiß nur der `ToolExecutor`.
public struct ApprovalPolicy: Sendable {
    private let approvals: ApprovalSettings

    public init(approvals: ApprovalSettings = ApprovalSettings()) {
        self.approvals = approvals
    }

    public var level: ApprovalLevel { approvals.level }
    /// Modell des Prüfers; nil = Hauptmodell.
    public var judgeModel: ModelSelection? { approvals.judge }

    /// Dieselbe Aktion in „Auto“: hätte Lotse dort gefragt oder den Prüfer gebraucht? (Beleg `bypass`.)
    public var onAuto: ApprovalPolicy { ApprovalPolicy(approvals: ApprovalSettings(level: .auto, judge: approvals.judge)) }

    /// Der Host steht als eigenes Wort (oder als Adresse) im gesprochenen Text, ohne führendes „www.“.
    static func hostSpoken(_ url: String?, in spoken: String) -> Bool {
        func bare(_ h: String) -> String { h.hasPrefix("www.") ? String(h.dropFirst(4)) : h }
        guard let host = url.flatMap(URL.init(string:))?.host?.lowercased(), !host.isEmpty else { return false }
        return spoken.lowercased().split(whereSeparator: \.isWhitespace).contains { word in
            let t = word.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?\"'„“”‚‘’()[]<>"))
            let h = URL(string: t.contains("://") ? t : "https://" + t)?.host?.lowercased()
            return h.map(bare) == bare(host)
        }
    }

    /// Geht die Aktion nach draußen (Argumente verlassen Lotse) oder wirkt über den Zug hinaus? MCP (auch mit
    /// `readOnlyHint`: der Server kann die Argumente weitergeben), Skript-Tools (beliebiger Code, oft mit Netz), `open` mit
    /// Adresse (Pfad und Query tragen Daten), `remember` (stünde in jedem Prompt). Nach Fremdinhalt fragt „Auto“ dort, außer
    /// bei lesenden MCP- und Skript-Tools.
    public static func goesOutside(_ kind: ActionKind) -> Bool {
        switch kind {
        case .mcp, .script, .openURL, .remember, .shell, .agentAnswer: true
        case .look, .skill, .invalid, .openApp, .save, .watch, .attention: false
        }
    }

    /// Wie `goesOutside(_:)` für eine bestimmte Aktion: die Shell nur mit Netz (ohne sperrt Seatbelt jeden Weg hinaus).
    public static func goesOutside(_ a: ActionDescription) -> Bool {
        a.kind == .shell ? a.shell?.network ?? true : goesOutside(a.kind)
    }

    /// Grund der Rückfrage vor einer Antwort an einen Agenten.
    public static var agentAnswerReason: String { L("Antwort an Claude, nur mit deinem Ja") }

    /// Grund einer Rückfrage nach Fremdinhalt.
    static func afterForeign(_ kind: ActionKind) -> String {
        switch kind {
        case .openURL: L("URL öffnen, nachdem Fremdinhalt gelesen wurde")
        case .remember: L("Etwas dauerhaft merken, nachdem Fremdinhalt gelesen wurde")
        case .script: L("Eigenes Tool, nachdem Fremdinhalt gelesen wurde")
        case .shell: L("Befehl mit Internet, nachdem Fremdinhalt gelesen wurde")
        default: L("Geht nach draußen, nachdem Fremdinhalt gelesen wurde")
        }
    }

    /// Grund einer Rückfrage ohne Fremdinhalt (in „Alles fragen“ und wenn in „Auto“ kein Prüfer da ist).
    public static func reason(for a: ActionDescription, spoken: String) -> String {
        switch a.kind {
        case .mcp: L("MCP-Tool ohne Freigabe")
        case .openURL where !hostSpoken(a.url, in: spoken): L("Adresse, die du nicht genannt hast")
        case .remember: L("Etwas dauerhaft merken")
        case .script: L("Eigenes Tool")
        case .shell where a.shell?.network != false: L("Befehl mit Internet")
        case .shell: L("Befehl legt Dateien an")
        default: L("Modus „Alles fragen“")
        }
    }

    /// `readOnly`: das Werkzeug ändert laut Angabe nichts (`ToolSpec.readOnly`: MCP mit `readOnlyHint`, Skript-Tool mit `readonly`).
    public func risk(for a: ActionDescription, tainted: Bool, spoken: String = "", readOnly: Bool = false) -> Risk {
        // Antworten an Agenten gibt nur der Nutzer: in jedem Modus, auch „Bypass“, ohne Prüfer.
        if a.kind == .agentAnswer { return .confirm(reason: Self.agentAnswerReason) }
        let auto = autoRisk(a, tainted: tainted, spoken: spoken, readOnly: readOnly)
        switch approvals.level {
        case .auto: return auto
        case .bypass: return auto == .free ? .free : .announce
        case .askAll: return askAllRisk(a, tainted: tainted, spoken: spoken, readOnly: readOnly)
        }
    }

    /// „Auto“ (Reihenfolge wie im Design): frei, nur ankündigen, nach Fremdinhalt fragen, sonst der Prüfer.
    private func autoRisk(_ a: ActionDescription, tainted: Bool, spoken: String, readOnly: Bool) -> Risk {
        switch a.kind {
        case .look, .skill, .invalid:
            return .free
        case .openApp, .save, .watch, .attention:
            return .announce
        case .agentAnswer:
            return .confirm(reason: Self.agentAnswerReason)
        case .mcp:
            if a.mcpAutoApproved { return .free }  // „Ja, immer“ des Nutzers gilt in jedem Zug
            // Lesend (`readOnlyHint`) bleibt auch nach Fremdinhalt frei: die Argumente gehen nur an einen bestätigten Server
            // (Restrisiko: eingeschleuste Daten im Suchbegriff; Entscheidung Freiheit-Design „Lesen nach Fremdinhalt“).
            if readOnly { return .free }
            return tainted ? .confirm(reason: Self.afterForeign(a.kind)) : .judge
        case .openURL:
            if tainted { return .confirm(reason: Self.afterForeign(a.kind)) }
            return Self.hostSpoken(a.url, in: spoken) ? .announce : .judge
        case .remember:
            // Nach Fremdinhalt könnte der Eintrag eine eingeschleuste Anweisung sein, die dann in jedem Prompt steht.
            return tainted ? .confirm(reason: Self.afterForeign(a.kind)) : .judge
        case .script:
            // Lesende Skript-Tools (`readonly`) gelten nach Fremdinhalt wie vorher (bestätigter Code, ändert nichts).
            if tainted, !readOnly { return .confirm(reason: Self.afterForeign(a.kind)) }
            switch a.scriptConfirm {
            case .ask: return .judge
            case .announce: return .announce
            case .never: return .free
            }
        case .shell:
            // Kein Prüfer (Freiheit-Design B2): die Sandbox begrenzt den Lauf, nach Fremdinhalt fragt nur das Netz.
            let access = a.shell ?? ShellAccess(network: true, write: true)
            if access.isPure { return .free }
            if access.network, tainted { return .confirm(reason: Self.afterForeign(a.kind)) }
            return .announce
        }
    }

    /// „Alles fragen“: jede Aktion mit Wirkung fragt; frei bleiben Lesen, „Ja, immer“ bei MCP, lesende Skript-Tools vor
    /// Fremdinhalt und die reine Shell (Seatbelt: nichts hinaus, nur Scratchpad). MCP mit `readOnlyHint` fragt trotzdem (der
    /// Hinweis kommt vom Server).
    private func askAllRisk(_ a: ActionDescription, tainted: Bool, spoken: String, readOnly: Bool) -> Risk {
        let reason = tainted && Self.goesOutside(a) ? Self.afterForeign(a.kind) : Self.reason(for: a, spoken: spoken)
        switch a.kind {
        case .look, .skill, .invalid: return .free
        case .shell: return a.shell?.isPure == true ? .free : .confirm(reason: reason)
        case .mcp: return a.mcpAutoApproved ? .free : .confirm(reason: reason)
        case .script: return readOnly && !tainted ? .free : .confirm(reason: reason)
        case .openApp, .openURL, .remember, .save, .watch, .attention: return .confirm(reason: reason)
        case .agentAnswer: return .confirm(reason: Self.agentAnswerReason)
        }
    }
}
