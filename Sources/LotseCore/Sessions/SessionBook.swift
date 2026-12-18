import Foundation
import os

/// Führt die Claude-Code-Sitzungen (Design-Nachtrag Leitstelle, Abschnitte 2 und 3): Liste (`claude agents --json`) und Hooks
/// schreiben über die Sitzungs-ID in denselben Eintrag. Daraus entstehen die Einträge in „Das musst du tun“ (`attention`) und
/// die Sitzungsliste (`sessions`). Zeigt selbst nichts an, startet nie einen Zug und entscheidet nie über eine Freigabe: Antworten
/// kommen nur über `prepareAnswer`, das die App erst nach einer Handlung des Nutzers aufruft.
public final class SessionBook: Sendable {
    /// Ohne Lebenszeichen fällt eine Sitzung, die nicht in der Liste steht, nach dieser Zeit weg.
    public static let maxAge: TimeInterval = 6 * 3600
    public static let maxEntries = 64, maxNotices = 8
    /// Eine Liste, die kürzer als das nach einem Hook-Ereignis gestartet ist, löscht dessen Frage nicht (Wettlauf Liste/Hook).
    public static let listGrace: TimeInterval = 2

    /// Was sich durch einen Aufruf geändert hat.
    public struct Update: Equatable, Sendable {
        /// Neue Einträge (für Meldungen).
        public var added: [AttentionItem] = []
        /// Wartende Hook-Anfragen, die jetzt `{}` bekommen (Sitzung läuft weiter, abgehakt, ersetzt).
        public var released: [String] = []
        /// Unter dieser Kennung soll die App die Verbindung des Hooks halten.
        public var hold: String?
        /// Liste oder Einträge haben sich geändert.
        public var changed = false

        public init(added: [AttentionItem] = [], released: [String] = [], hold: String? = nil, changed: Bool = false) {
            self.added = added; self.released = released; self.hold = hold; self.changed = changed
        }
    }

    struct Ask: Equatable {
        var item: String
        var kind: AttentionItem.Kind
        var request: String?
        var tool: String?
        var preview: String?
        var questions: [ClaudeHookEvent.Question]
        var toolInput: JSONValue?
        var since: Date
        var subagent: Bool
    }

    struct Mark: Equatable {
        var item: String
        var text: String?
        var at: Date
    }

    struct Entry: Equatable {
        var name: String?
        var folder: String?
        var pid: Int32?
        var listStatus: ClaudeAgent.Status?
        var listWait: ClaudeWait?
        var hookWorking = false
        var hooks = false
        var changed: Date
        var seen: Date
        var ask: Ask?
        /// Eintrag „wartet“ nur aus der Liste.
        var wait: Mark?
        /// Abgehakt, solange die Liste weiter „wartet“ meldet.
        var waitDismissed = false
        var done: Mark?
        var failure: Mark?
        var location: SessionLocation?
        var summary: String?
    }

    struct State {
        var entries: [String: Entry] = [:]
        var notices: [AttentionItem] = []
        var counter = 0
        var requests = 0
        mutating func nextItem() -> String { counter += 1; return "a\(counter)" }
        mutating func nextRequest() -> String { requests += 1; return "r\(requests)" }
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

    // MARK: Lesen

    /// „Das musst du tun“, sortiert.
    public var attention: [AttentionItem] { state.withLockUnchecked { Self.items($0) } }

    /// Sitzungen: wartende, arbeitende, fertige, bereite; je Gruppe jüngster Wechsel zuerst.
    public var sessions: [AgentSession] {
        state.withLockUnchecked { st in
            st.entries.map { Self.session($0.key, $0.value) }
                .sorted { a, b in a.state != b.state ? a.state < b.state : (a.changed != b.changed ? a.changed > b.changed : a.id < b.id) }
        }
    }

    public func location(session: String) -> SessionLocation? {
        state.withLockUnchecked { st in
            guard let e = st.entries[session] else { return nil }
            var l = e.location ?? SessionLocation()
            if l.pid == nil { l.pid = e.pid }
            return l.isEmpty ? nil : l
        }
    }

    public func folder(session: String) -> String? { state.withLockUnchecked { $0.entries[session]?.folder } }

    // MARK: Liste

    /// Neue Liste aus `claude agents --json`, gestartet um `taken`. Sitzungen, die fehlen und deren Prozess nicht mehr lebt,
    /// fallen weg.
    public func apply(list: [ClaudeAgent], taken: Date, alive: (Int32) -> Bool) -> Update {
        let t = now()
        return state.withLockUnchecked { st in
            let before = Self.items(st)
            var u = Update()
            var listed = Set<String>()
            for a in list {
                listed.insert(a.sessionID)
                var e = st.entries[a.sessionID] ?? Entry(changed: t, seen: t)
                let wasBusy = e.listStatus == .busy
                if let n = a.name.map(AgentSession.cleanName), !n.isEmpty { e.name = n }
                e.folder = AgentSession.cleanFolder(a.cwd) ?? e.folder
                e.pid = a.pid ?? e.pid
                if e.listStatus != a.status { e.changed = t }
                e.listStatus = a.status
                e.seen = t
                // Läuft weiter: eine Frage aus einem Hook, die älter ist als diese Liste, ist beantwortet (im Terminal).
                if a.status != .waiting, let ask = e.ask, taken.timeIntervalSince(ask.since) > Self.listGrace {
                    if let r = ask.request { u.released.append(r) }
                    e.ask = nil
                }
                if a.status != .waiting { e.waitDismissed = false; e.wait = nil }
                e.listWait = a.waitKind
                if a.status == .waiting, e.ask == nil, !e.waitDismissed, e.wait == nil { e.wait = Mark(item: st.nextItem(), text: nil, at: t) }
                // Ohne Hooks: von „arbeitet“ zu „bereit“ heißt fertig.
                if !e.hooks, wasBusy, a.status == .idle, e.done == nil { e.done = Mark(item: st.nextItem(), text: nil, at: t) }
                st.entries[a.sessionID] = e
            }
            let shownBefore = Self.shown(st)
            for (id, e) in st.entries where !listed.contains(id) {
                let gone = e.pid.map { !alive($0) } ?? (t.timeIntervalSince(e.seen) >= Self.maxAge)
                if gone {
                    if let r = e.ask?.request { u.released.append(r) }
                    st.entries[id] = nil
                }
            }
            Self.trim(&st, &u)
            Self.finish(&u, before: before, after: Self.items(st))
            if shownBefore != Self.shown(st) { u.changed = true }
            return u
        }
    }

    /// Was die Sitzungsliste zeigt (ohne Lebenszeichen), um Änderungen zu erkennen.
    static func shown(_ st: State) -> [String: [String?]] {
        st.entries.mapValues { e in
            let s = session("", e)
            return [s.state.rawValue, s.name, s.folder, s.pid.map(String.init)]
        }
    }

    // MARK: Hooks

    public func apply(_ ev: ClaudeHookEvent) -> Update {
        let t = now()
        return state.withLockUnchecked { st in
            let before = Self.items(st)
            var u = Update()
            if ev.event == .sessionEnd {
                if let r = st.entries[ev.sessionID]?.ask?.request { u.released.append(r) }
                st.entries[ev.sessionID] = nil
                Self.finish(&u, before: before, after: Self.items(st))
                return u
            }
            var e = st.entries[ev.sessionID] ?? Entry(changed: t, seen: t)
            e.hooks = true
            e.seen = t
            e.folder = AgentSession.cleanFolder(ev.cwd) ?? e.folder
            if !ev.location.isEmpty, ev.agentID == nil || e.location == nil { e.location = ev.location }
            if let pid = ev.location.pid { e.pid = pid }
            func releaseAsk() {
                if let r = e.ask?.request { u.released.append(r) }
                e.ask = nil
            }
            func working(_ w: Bool) {
                if e.hookWorking != w { e.changed = t }
                e.hookWorking = w
            }
            switch ev.event {
            case .sessionStart:
                releaseAsk()
                e.done = nil; e.failure = nil; e.wait = nil
                working(false)
            case .userPromptSubmit:
                releaseAsk()
                e.done = nil; e.failure = nil; e.wait = nil; e.waitDismissed = false
                working(true)
            case .permissionRequest:
                releaseAsk()  // eine neue Anfrage ersetzt die alte
                e.wait = nil
                e.waitDismissed = false
                let kind: AttentionItem.Kind = ev.isQuestion ? .question : .permission
                let request = ev.hold ? st.nextRequest() : nil
                e.ask = Ask(item: st.nextItem(), kind: kind, request: request, tool: ev.toolName, preview: ev.preview, questions: ev.questions,
                            toolInput: ev.toolInput, since: t, subagent: ev.agentID != nil)
                u.hold = request
                e.changed = t
            case .postToolUse, .postToolUseFailure:
                // Nur die Anfrage zu genau diesem Werkzeug ist erledigt (parallele Werkzeuge laufen weiter).
                if let ask = e.ask, ask.tool == ev.toolName, ask.preview == ev.preview { releaseAsk() }
                working(true)
            case .interrupt:
                releaseAsk()
                e.wait = nil
                working(false)
            case .stop:
                releaseAsk()
                e.wait = nil
                if ev.agentID == nil {
                    e.done = Mark(item: e.done?.item ?? st.nextItem(), text: AttentionItem.clean(ev.message, AttentionItem.maxDetail), at: t)
                    working(false)
                }
            case .stopFailure:
                releaseAsk()
                e.failure = Mark(item: st.nextItem(), text: AttentionItem.clean(ev.error, AttentionItem.maxDetail), at: t)
                working(false)
            case .sessionEnd:
                break
            }
            st.entries[ev.sessionID] = e
            Self.trim(&st, &u)
            Self.finish(&u, before: before, after: Self.items(st))
            return u
        }
    }

    /// Die Verbindung eines gehaltenen Hooks ist weg (Claude Code hat ihn beendet): nur noch hinführen.
    public func requestGone(_ request: String) -> Update {
        state.withLockUnchecked { st in
            let before = Self.items(st)
            var u = Update()
            for (id, e) in st.entries where e.ask?.request == request { st.entries[id]?.ask?.request = nil }
            Self.finish(&u, before: before, after: Self.items(st))
            return u
        }
    }

    // MARK: Nutzer

    /// Abhaken: Freigabe/Frage gibt den Hook frei (das Terminal fragt weiter) und verschwindet, bis die Sitzung Neues meldet;
    /// fertig/Fehler gelten als gesehen; Meldungen fallen weg.
    public func dismiss(_ item: String) -> Update {
        state.withLockUnchecked { st in
            let before = Self.items(st)
            var u = Update()
            st.notices.removeAll { $0.id == item }
            for (id, var e) in st.entries {
                if e.ask?.item == item {
                    if let r = e.ask?.request { u.released.append(r) }
                    e.ask = nil
                    e.waitDismissed = true
                }
                if e.wait?.item == item { e.wait = nil; e.waitDismissed = true }
                if e.done?.item == item { e.done = nil }
                if e.failure?.item == item { e.failure = nil }
                st.entries[id] = e
            }
            Self.finish(&u, before: before, after: Self.items(st))
            return u
        }
    }

    /// Nach dem Sprung: fertig und Fehler dieser Sitzung gelten als gesehen.
    public func seen(session: String) -> Update {
        state.withLockUnchecked { st in
            let before = Self.items(st)
            var u = Update()
            st.entries[session]?.done = nil
            st.entries[session]?.failure = nil
            Self.finish(&u, before: before, after: Self.items(st))
            return u
        }
    }

    public enum AnswerProblem: Error, Equatable {
        /// Kein offener Eintrag mit dieser Kennung (schon beantwortet, weitergelaufen).
        case notOpen
        /// Lotse kann nur hinführen (kein gehaltener Hook, Freitext, Mehrfachauswahl).
        case notAnswerable
        /// Passt nicht zum Eintrag (z. B. Option bei einer Freigabe).
        case wrongAnswer
    }

    /// Antwort für einen gehaltenen Hook: Kennung der Anfrage und die Zeile für Claude Code.
    public struct PreparedAnswer: Equatable, Sendable {
        public var request: String
        public var reply: String
    }

    /// Die Antwort des Nutzers als Hook-Ausgabe; der Eintrag bleibt, bis `answered` (die App hat sie zugestellt).
    public func prepareAnswer(_ item: String, _ answer: AttentionItem.Answer) -> Result<PreparedAnswer, AnswerProblem> {
        state.withLockUnchecked { st in
            guard let ask = st.entries.values.compactMap(\.ask).first(where: { $0.item == item }) else { return .failure(.notOpen) }
            let possible = Self.answers(ask)
            guard let request = ask.request, !possible.isEmpty else { return .failure(.notAnswerable) }
            guard possible.contains(where: { $0.key == answer.key }) else { return .failure(.wrongAnswer) }
            switch (ask.kind, answer) {
            case (.permission, .allow): return .success(PreparedAnswer(request: request, reply: ClaudeHookReply.permission(allow: true)))
            case (.permission, .deny): return .success(PreparedAnswer(request: request, reply: ClaudeHookReply.permission(allow: false)))
            case (.question, .option(let i, _)):
                guard let q = ask.questions.first, i < q.options.count, let input = ask.toolInput,
                      let reply = ClaudeHookReply.answer(toolInput: input, question: q.question, label: q.options[i]) else { return .failure(.wrongAnswer) }
                return .success(PreparedAnswer(request: request, reply: reply))
            default:
                return .failure(.wrongAnswer)
            }
        }
    }

    /// Zugestellt: die Frage ist weg, die Sitzung arbeitet weiter.
    public func answered(_ item: String) -> Update {
        let t = now()
        return state.withLockUnchecked { st in
            let before = Self.items(st)
            var u = Update()
            for (id, e) in st.entries where e.ask?.item == item {
                st.entries[id]?.ask = nil
                st.entries[id]?.hookWorking = true
                st.entries[id]?.changed = t
            }
            Self.finish(&u, before: before, after: Self.items(st))
            return u
        }
    }

    /// Wichtige Meldung (Abschnitt 8) als Eintrag.
    public func addNotice(_ line: String) -> Update {
        let t = now()
        return state.withLockUnchecked { st in
            let before = Self.items(st)
            var u = Update()
            guard let text = AttentionItem.clean(line, AttentionItem.maxDetail) else { return u }
            st.notices.append(AttentionItem(id: st.nextItem(), session: "", kind: .notice, place: "", detail: text, since: t))
            if st.notices.count > Self.maxNotices { st.notices.removeFirst(st.notices.count - Self.maxNotices) }
            Self.finish(&u, before: before, after: Self.items(st))
            return u
        }
    }

    /// Eine Zeile „was geht ab“ (Abschnitt 8) zur Sitzung.
    public func setSummary(_ line: String?, session: String) -> Update {
        state.withLockUnchecked { st in
            var u = Update()
            guard st.entries[session] != nil else { return u }
            let clean = AttentionItem.clean(line, AttentionItem.maxPreview)
            if st.entries[session]?.summary != clean { st.entries[session]?.summary = clean; u.changed = true }
            return u
        }
    }

    public func summary(session: String) -> String? { state.withLockUnchecked { $0.entries[session]?.summary } }

    /// Sitzungen, deren Prozess nicht mehr lebt, fallen weg; ohne PID nach `maxAge` ohne Lebenszeichen.
    public func prune(alive: (Int32) -> Bool) -> Update {
        let t = now()
        return state.withLockUnchecked { st in
            let before = Self.items(st)
            var u = Update()
            for (id, e) in st.entries {
                let gone = e.pid.map { !alive($0) } ?? (t.timeIntervalSince(e.seen) >= Self.maxAge)
                if gone {
                    if let r = e.ask?.request { u.released.append(r) }
                    st.entries[id] = nil
                }
            }
            Self.finish(&u, before: before, after: Self.items(st))
            return u
        }
    }

    // MARK: Ableiten

    static func place(_ e: Entry) -> String {
        if let f = e.folder {
            let base = AgentSession.cleanName(URL(fileURLWithPath: f).lastPathComponent)
            if !base.isEmpty, base != "/" { return base }
        }
        return e.name ?? "Claude"
    }

    static func answers(_ ask: Ask) -> [AttentionItem.Answer] {
        guard ask.request != nil else { return [] }
        switch ask.kind {
        case .permission: return [.allow, .deny]
        case .question:
            guard ask.questions.count == 1, let q = ask.questions.first, !q.multiSelect, ask.toolInput != nil else { return [] }
            return q.options.enumerated().map { .option($0.offset, $0.element) }
        default: return []
        }
    }

    static func items(_ st: State) -> [AttentionItem] {
        var out = st.notices
        for (id, e) in st.entries {
            let place = place(e)
            if let ask = e.ask {
                let detail = ask.kind == .question ? AttentionItem.clean(ask.questions.first?.question, AttentionItem.maxDetail) : nil
                out.append(AttentionItem(id: ask.item, session: id, kind: ask.kind, place: place, tool: ask.tool.flatMap { AttentionItem.clean($0, 40) },
                                         preview: AttentionItem.clean(ask.preview, AttentionItem.maxPreview), detail: detail, since: ask.since,
                                         answers: answers(ask).map(cleanAnswer), summary: e.summary))
            } else if let w = e.wait {
                out.append(AttentionItem(id: w.item, session: id, kind: e.listWait == .question ? .question : .permission, place: place,
                                         since: w.at, fromListOnly: true, summary: e.summary))
            }
            if let f = e.failure {
                out.append(AttentionItem(id: f.item, session: id, kind: .error, place: place, detail: f.text, since: f.at, summary: e.summary))
            }
            if let d = e.done, e.ask == nil, e.wait == nil {
                out.append(AttentionItem(id: d.item, session: id, kind: .done, place: place, detail: d.text, since: d.at, summary: e.summary))
            }
        }
        return AttentionItem.sorted(out)
    }

    static func cleanAnswer(_ a: AttentionItem.Answer) -> AttentionItem.Answer {
        if case .option(let i, let label) = a { return .option(i, Notice.clean(label, limit: 60)) }
        return a
    }

    static func session(_ id: String, _ e: Entry) -> AgentSession {
        let state: AgentSession.State
        if e.ask != nil || e.listStatus == .waiting { state = .waiting }
        else if e.listStatus == .busy || (e.listStatus == nil && e.hookWorking) { state = .working }
        else if e.done != nil || e.failure != nil { state = .done }
        else if e.listStatus == .idle || e.hooks { state = .idle }
        else { state = .unknown }
        return AgentSession(id: id, agent: "claude", name: e.name ?? place(e), folder: e.folder, state: state, changed: e.changed, seen: e.seen,
                            pid: e.pid, summary: e.summary)
    }

    static func finish(_ u: inout Update, before: [AttentionItem], after: [AttentionItem]) {
        let old = Set(before.map(\.id))
        u.added = after.filter { !old.contains($0.id) }
        if before != after || !u.released.isEmpty { u.changed = true }
    }

    private static func trim(_ st: inout State, _ u: inout Update) {
        guard st.entries.count > maxEntries else { return }
        let drop = st.entries.sorted { $0.value.seen < $1.value.seen }.prefix(st.entries.count - maxEntries).map(\.key)
        for k in drop {
            if let r = st.entries[k]?.ask?.request { u.released.append(r) }
            st.entries[k] = nil
        }
        u.changed = true
    }
}
