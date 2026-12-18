import Foundation

/// Was die Pills zeigen (Plan Schritt 4): höchstens `limit` Sitzungen in Buch-Reihenfolge, der Rest als Zahl.
public enum SessionPills {
    public static let limit = 6
    /// Name in der Pill: höchstens so viele Zeichen, sonst gekürzt mit „…“.
    public static let maxName = 18
    /// So lange stehen die Pills nach kurzem Antippen der Sprechtaste.
    public static let tapSeconds = 3.0

    public static func visible(_ sessions: [AgentSession], limit: Int = SessionPills.limit) -> (shown: [AgentSession], more: Int) {
        (Array(sessions.prefix(limit)), max(0, sessions.count - limit))
    }

    /// Pills sind zu sehen: eingeschaltet, Sitzungen da, und Lotse hört zu (ohne offene Rückfrage; beim Loslassen gehen sie mit
    /// der Aufnahme) oder die Sprechtaste wurde in Ruhe angetippt (`tapped`, nur solange die Insel ruht).
    public static func shown(mode: IslandMode, confirming: Bool, tapped: Bool, enabled: Bool, count: Int) -> Bool {
        guard enabled, count > 0 else { return false }
        switch mode {
        case .listening: return !confirming
        case .idle: return tapped
        default: return false
        }
    }

    /// Kurzer Name für die Pill (Fremdinhalt ist schon bereinigt, `AgentSession.cleanName`).
    public static func shortName(_ name: String, max: Int = SessionPills.maxName) -> String {
        name.count <= max ? name : String(name.prefix(max - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// Zustand für Nutzer (VoiceOver, Hilfe der Pill).
    public static func stateText(_ state: AgentSession.State) -> String {
        switch state {
        case .waiting: L("wartet auf dich")
        case .working: L("arbeitet")
        case .done: L("fertig")
        case .idle: L("bereit")
        case .unknown: L("läuft")
        }
    }

    /// Eine Zeile je Pill für VoiceOver: „claude · checkout fix, wartet auf dich“.
    public static func spoken(_ s: AgentSession) -> String { "\(s.agent) · \(s.name), \(stateText(s.state))" }
}
