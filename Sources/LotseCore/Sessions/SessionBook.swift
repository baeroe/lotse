import Foundation
import os

/// Führt die Agenten-Sitzungen aus den Hooks (Design-Nachtrag Leitstelle), sortiert (`sessions`). Ein Hook liefert den Wechsel
/// der Sitzung zurück, daraus entsteht höchstens eine Meldung (`SessionChange.notice`). Zeigt selbst nichts an und startet nie
/// einen Zug.
public final class SessionBook: Sendable {
    /// Ohne Lebenszeichen und ohne PID fällt eine Sitzung nach dieser Zeit weg.
    public static let maxAge: TimeInterval = 6 * 3600
    /// Höchstens so viele Sitzungen (darüber fallen die mit dem ältesten Lebenszeichen weg).
    public static let maxEntries = 64

    struct Entry: Equatable, Sendable {
        var agent: String
        var name: String?
        var folder: String?
        var state: AgentSession.State
        var changed: Date
        var seen: Date
        var pid: Int32?
    }

    private let state = OSAllocatedUnfairLock(initialState: [String: Entry]())
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

    /// Sortiert: wartende, arbeitende, fertige, bereite, unbekannte; je Gruppe jüngster Wechsel zuerst.
    public var sessions: [AgentSession] { state.withLock { Self.list($0) } }

    /// Meldung eines Hooks; `ended` entfernt die Sitzung (keine Meldung).
    public func report(_ r: SessionReport) -> SessionChange? {
        let t = now()
        return state.withLock { st in
            if r.state == .ended {
                st[r.id] = nil
                return nil
            }
            let s: AgentSession.State = switch r.state {
            case .working: .working
            case .waiting: .waiting
            case .done: .done
            case .idle, .ended: .idle
            }
            let previous = st[r.id]?.state
            var e = st[r.id] ?? Entry(agent: r.agent, name: nil, folder: nil, state: .unknown, changed: .distantPast, seen: t)
            if e.state != s { e.state = s; e.changed = t }
            e.agent = r.agent
            e.seen = t
            if let n = r.name.map(AgentSession.cleanName), !n.isEmpty { e.name = n }
            e.folder = AgentSession.cleanFolder(r.folder) ?? e.folder
            e.pid = r.pid ?? e.pid
            st[r.id] = e
            Self.trim(&st)
            guard let session = Self.session(r.id, e) else { return nil }
            return SessionChange(session: session, previous: previous)
        }
    }

    /// Sitzungen, deren Prozess nicht mehr lebt, fallen weg; ohne PID nach `maxAge` ohne Lebenszeichen.
    public func prune(alive: (Int32) -> Bool) {
        let t = now()
        state.withLockUnchecked { st in
            st = st.filter { _, e in
                if let pid = e.pid { return alive(pid) }
                return t.timeIntervalSince(e.seen) < Self.maxAge
            }
        }
    }

    static func session(_ id: String, _ e: Entry) -> AgentSession? {
        let name = e.name ?? e.folder.map { AgentSession.cleanName(URL(fileURLWithPath: $0).lastPathComponent) } ?? e.agent
        return AgentSession(id: id, agent: e.agent, name: name, folder: e.folder, state: e.state,
                            changed: e.changed == .distantPast ? e.seen : e.changed, seen: e.seen, pid: e.pid)
    }

    static func list(_ st: [String: Entry]) -> [AgentSession] {
        st.compactMap { session($0.key, $0.value) }
            .sorted { a, b in a.state != b.state ? a.state < b.state : (a.changed != b.changed ? a.changed > b.changed : a.id < b.id) }
    }

    private static func trim(_ entries: inout [String: Entry]) {
        guard entries.count > maxEntries else { return }
        let drop = entries.sorted { $0.value.seen < $1.value.seen }.prefix(entries.count - maxEntries).map(\.key)
        for k in drop { entries[k] = nil }
    }
}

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
