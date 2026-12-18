import Foundation
import os

/// Führt alle Agenten-Sitzungen (Design-Nachtrag Sitzungen): je Quelle eigene Einträge (herdr-Panes, Hooks, Prozesse), nach
/// außen zusammengeführt und sortiert (`sessions`). Ereignisse (herdr-Status, Hook) liefern den Wechsel der zusammengeführten
/// Sitzung zurück, daraus entsteht höchstens eine Meldung (`SessionChange.notice`); Listen (herdr `agent.list`, Prozess-Lauf)
/// melden nie etwas. Zeigt selbst nichts an und startet nie einen Zug.
public final class SessionBook: Sendable {
    /// Ohne Lebenszeichen und ohne PID fällt eine Sitzung nach dieser Zeit weg.
    public static let maxAge: TimeInterval = 6 * 3600
    /// Höchstens so viele Einträge je Quelle (darüber fallen die mit dem ältesten Lebenszeichen weg).
    public static let maxEntries = 64

    struct Entry: Equatable, Sendable {
        var agent: String
        var name: String?
        var folder: String?
        var state: AgentSession.State
        var changed: Date
        var seen: Date
        var pane: String?
        var pid: Int32?
    }

    struct State: Sendable {
        var herdr: [String: Entry] = [:]
        var hooks: [String: Entry] = [:]
        var processes: [Int32: Entry] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

    /// Zusammengeführt und sortiert: wartende, arbeitende, fertige, bereite, unbekannte; je Gruppe jüngster Wechsel zuerst.
    public var sessions: [AgentSession] { state.withLock { Self.merge($0).sessions } }

    // MARK: herdr

    /// Neue Liste aus `agent.list`: ersetzt alle herdr-Einträge. `statesForNew: false` (Liste nach einem Ereignis für ein
    /// unbekanntes Pane) übernimmt den Zustand nur für schon bekannte Panes; neue stehen auf `unknown`, damit das Ereignis danach
    /// ein Wechsel bleibt.
    public func herdrSnapshot(_ agents: [HerdrAgent], statesForNew: Bool = true) {
        let t = now()
        state.withLock { st in
            var next: [String: Entry] = [:]
            for a in agents {
                let listed = a.status.map(AgentSession.State.init(herdr:)) ?? .unknown
                if var e = st.herdr[a.paneID] {
                    e.agent = Self.agent(a.agent) ?? e.agent
                    e.name = AgentSession.cleanName(a.name)
                    e.folder = AgentSession.cleanFolder(a.folder) ?? e.folder
                    if e.state != listed, listed != .unknown { e.state = listed; e.changed = t }
                    e.seen = t
                    next[a.paneID] = e
                } else {
                    next[a.paneID] = Entry(agent: Self.agent(a.agent) ?? "herdr", name: AgentSession.cleanName(a.name),
                                           folder: AgentSession.cleanFolder(a.folder), state: statesForNew ? listed : .unknown,
                                           changed: statesForNew ? t : .distantPast, seen: t, pane: a.paneID)
                }
            }
            st.herdr = next
        }
    }

    /// Statuswechsel aus dem herdr-Abo.
    public func herdrStatus(pane: String, agent: String?, status: String) -> SessionChange? {
        let t = now()
        return update(key: .herdr(pane)) { st in
            var e = st.herdr[pane] ?? Entry(agent: Self.agent(agent) ?? "herdr", name: nil, folder: nil, state: .unknown,
                                            changed: .distantPast, seen: t, pane: pane)
            let s = AgentSession.State(herdr: status)
            if e.state != s { e.state = s; e.changed = t }
            e.seen = t
            if e.agent == "herdr", let a = Self.agent(agent) { e.agent = a }  // die Liste weiß es genauer
            st.herdr[pane] = e
        }
    }

    /// herdr ist weg (Socket fehlt, abgeschaltet): alle herdr-Einträge fallen weg.
    public func herdrClear() { state.withLock { $0.herdr = [:] } }

    // MARK: Hooks

    /// Meldung eines Hooks; `ended` entfernt die Sitzung (keine Meldung).
    public func report(_ r: SessionReport) -> SessionChange? {
        let t = now()
        if r.state == .ended {
            state.withLock { st in
                st.hooks[r.id] = nil
                if let pid = r.pid { st.processes[pid] = nil }
            }
            return nil
        }
        return update(key: .hook(r.id)) { st in
            let s: AgentSession.State = switch r.state {
            case .working: .working
            case .waiting: .waiting
            case .done: .done
            case .idle, .ended: .idle
            }
            var e = st.hooks[r.id] ?? Entry(agent: r.agent, name: nil, folder: nil, state: .unknown, changed: .distantPast, seen: t)
            if e.state != s { e.state = s; e.changed = t }
            e.agent = r.agent
            e.seen = t
            if let n = r.name.map(AgentSession.cleanName), !n.isEmpty { e.name = n }
            e.folder = AgentSession.cleanFolder(r.folder) ?? e.folder
            e.pid = r.pid ?? e.pid
            e.pane = r.pane ?? e.pane
            st.hooks[r.id] = e
            Self.trim(&st.hooks)
        }
    }

    // MARK: Prozesse

    /// Ergebnis eines Prozess-Laufs: ersetzt die Prozess-Einträge; Hook-Sitzungen, deren Prozess nicht mehr lebt, fallen weg,
    /// Hook-Sitzungen ohne PID nach `maxAge` ohne Lebenszeichen.
    public func processSnapshot(_ found: [AgentProcess], alive: (Int32) -> Bool) {
        let t = now()
        state.withLockUnchecked { st in
            var next: [Int32: Entry] = [:]
            for p in found {
                var e = st.processes[p.pid] ?? Entry(agent: p.agent, name: nil, folder: nil, state: .unknown, changed: .distantPast, seen: t, pid: p.pid)
                e.folder = AgentSession.cleanFolder(p.folder) ?? e.folder
                e.seen = t
                next[p.pid] = e
            }
            st.processes = next
            Self.trim(&st.processes)
            st.hooks = st.hooks.filter { _, e in
                if let pid = e.pid { return alive(pid) }
                return t.timeIntervalSince(e.seen) < Self.maxAge
            }
        }
    }

    /// Prozess-Erkennung abgeschaltet: Prozess-Einträge fallen weg.
    public func processClear() { state.withLock { $0.processes = [:] } }

    // MARK: Zusammenführen

    enum Key: Hashable { case herdr(String), hook(String), process(Int32) }

    /// Ändert den Zustand und liefert den Wechsel der Sitzung, zu der `key` danach gehört.
    private func update(key: Key, _ change: (inout State) -> Void) -> SessionChange? {
        state.withLockUnchecked { st in
            let before = Self.merge(st)
            change(&st)
            let after = Self.merge(st)
            guard let id = after.owner[key], let session = after.sessions.first(where: { $0.id == id }) else { return nil }
            // Neuer Eintrag in einer schon bekannten Sitzung (Hook im herdr-Pane): deren Zustand vorher.
            let previous = before.sessions.first { $0.id == (before.owner[key] ?? id) }?.state
            return SessionChange(session: session, previous: previous)
        }
    }

    /// Sitzungen samt der Zuordnung Eintrag → Sitzung. Hook mit Pane → herdr-Sitzung des Panes; Prozess mit PID eines Hooks →
    /// dieser Hook; sonst Prozess mit Agent und Ordner einer herdr-Sitzung ohne PID → diese; sonst eigene Sitzung.
    static func merge(_ st: State) -> (sessions: [AgentSession], owner: [Key: String]) {
        var parts: [String: [(AgentSession.Source, Entry)]] = [:]
        var owner: [Key: String] = [:]
        var order: [String] = []
        func add(_ id: String, _ key: Key, _ source: AgentSession.Source, _ e: Entry) {
            if parts[id] == nil { order.append(id) }
            parts[id, default: []].append((source, e))
            owner[key] = id
        }
        for pane in st.herdr.keys.sorted() { add("herdr:\(pane)", .herdr(pane), .herdr, st.herdr[pane]!) }
        for id in st.hooks.keys.sorted() {
            let e = st.hooks[id]!
            if let pane = e.pane, st.herdr[pane] != nil { add("herdr:\(pane)", .hook(id), .hook, e) } else { add("hook:\(id)", .hook(id), .hook, e) }
        }
        for pid in st.processes.keys.sorted() {
            let e = st.processes[pid]!
            if let id = owner.first(where: { k, _ in if case .hook(let h) = k { st.hooks[h]?.pid == pid } else { false } })?.value {
                add(id, .process(pid), .process, e)
                continue
            }
            let herdrMatch = order.first { id in
                guard let p = parts[id], p.contains(where: { $0.0 == .herdr }), !p.contains(where: { $0.1.pid != nil }) else { return false }
                return p.contains { $0.0 == .herdr && $0.1.agent == e.agent && $0.1.folder != nil && $0.1.folder == e.folder }
            }
            add(herdrMatch ?? "process:\(pid)", .process(pid), .process, e)
        }
        let sessions = order.compactMap { id -> AgentSession? in
            guard let p = parts[id], !p.isEmpty else { return nil }
            // Zustand: jüngster Wechsel; ein unbekannter zählt nur ohne bekannten.
            let known = p.filter { $0.1.state != .unknown }
            let lead = (known.isEmpty ? p : known).max { $0.1.changed < $1.1.changed }!.1
            let rank: [AgentSession.Source] = [.herdr, .hook, .process]
            let sorted = p.sorted { rank.firstIndex(of: $0.0)! < rank.firstIndex(of: $1.0)! }
            let folder = sorted.lazy.compactMap { $0.1.folder }.first
            let agent = sorted.first { $0.1.agent != "herdr" }?.1.agent ?? sorted[0].1.agent
            let name = sorted.lazy.compactMap { $0.1.name }.first { !$0.isEmpty }
                ?? folder.map { AgentSession.cleanName(URL(fileURLWithPath: $0).lastPathComponent) } ?? agent
            return AgentSession(id: id, agent: agent, name: name, folder: folder, state: lead.state,
                                changed: lead.changed == .distantPast ? p.map(\.1.seen).min()! : lead.changed,
                                seen: p.map(\.1.seen).max()!, sources: Set(p.map(\.0)),
                                pane: sorted.lazy.compactMap { $0.1.pane }.first, pid: sorted.lazy.compactMap { $0.1.pid }.first)
        }
        return (sessions.sorted { a, b in a.state != b.state ? a.state < b.state : (a.changed != b.changed ? a.changed > b.changed : a.id < b.id) }, owner)
    }

    private static func agent(_ raw: String?) -> String? {
        guard let raw, SessionReport.validAgent(raw.lowercased()) else { return nil }
        return raw.lowercased()
    }

    private static func trim<K: Hashable>(_ entries: inout [K: Entry]) {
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
