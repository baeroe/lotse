import Foundation

/// Eine laufende Sitzung eines Coding-Agenten (Design-Nachtrag Sitzungen): aus herdr, aus einem Hook (`Lotse session`) oder als
/// erkannter Prozess, im `SessionBook` zu einer Sitzung zusammengeführt. Name und Ordner kommen von außen (Fremdinhalt): eine
/// Zeile, Unsichtbares entfernt, gekürzt.
public struct AgentSession: Equatable, Sendable, Identifiable {
    public static let maxName = 60, maxFolder = 300

    /// Reihenfolge der Fälle = Reihenfolge in Pills, Menü und Werkzeug.
    public enum State: String, CaseIterable, Comparable, Sendable {
        /// Wartet auf eine Antwort oder Freigabe.
        case waiting
        case working
        /// Fertig, noch nicht angesehen.
        case done
        /// Bereit (herdr: angesehen; Hook: Sitzung gestartet).
        case idle
        /// Nur als Prozess bekannt.
        case unknown

        public static func < (a: State, b: State) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }

        /// herdr-Status (`idle`, `working`, `blocked`, `done`, `unknown`).
        public init(herdr status: String) {
            self = status == "blocked" ? .waiting : State(rawValue: status) ?? .unknown
        }

        /// Englisch fürs Modell.
        public var modelText: String {
            switch self {
            case .waiting: "waiting for you"
            case .working: "working"
            case .done: "finished"
            case .idle: "ready"
            case .unknown: "running (state unknown)"
            }
        }
    }

    public enum Source: String, Comparable, Sendable {
        case herdr, hook, process
        public static func < (a: Source, b: Source) -> Bool { a.rawValue < b.rawValue }
    }

    public var id: String
    public var agent: String
    public var name: String
    public var folder: String?
    public var state: State
    /// Letzter Zustandswechsel.
    public var changed: Date
    /// Letztes Lebenszeichen.
    public var seen: Date
    public var sources: Set<Source>
    /// Sprungziel in herdr.
    public var pane: String?
    /// Prozess des Agenten (Sprung zur Terminal-App, Aufräumen, wenn er endet).
    public var pid: Int32?

    public init(id: String, agent: String, name: String, folder: String? = nil, state: State, changed: Date, seen: Date? = nil,
                sources: Set<Source>, pane: String? = nil, pid: Int32? = nil) {
        self.id = id; self.agent = agent; self.name = name; self.folder = folder; self.state = state; self.changed = changed
        self.seen = seen ?? changed; self.sources = sources; self.pane = pane; self.pid = pid
    }

    /// Name aus fremder Quelle: eine Zeile, gekürzt.
    public static func cleanName(_ raw: String) -> String { Notice.clean(raw, limit: maxName) }

    /// Ordner aus fremder Quelle: eine Zeile, gekürzt; leer → nil.
    public static func cleanFolder(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let f = Notice.clean(raw, limit: maxFolder)
        return f.isEmpty ? nil : f
    }

    /// Ordner kurz: `~` für das Home, sonst wie er ist.
    public static func displayFolder(_ folder: String, home: String = NSHomeDirectory()) -> String {
        guard !home.isEmpty, home != "/" else { return folder }
        if folder == home { return "~" }
        return folder.hasPrefix(home + "/") ? "~" + folder.dropFirst(home.count) : folder
    }
}

/// Ein Zustandswechsel einer (zusammengeführten) Sitzung durch ein Ereignis; daraus entsteht höchstens eine Meldung.
public struct SessionChange: Equatable, Sendable {
    public var session: AgentSession
    /// Zustand vorher; nil = die Sitzung gab es noch nicht.
    public var previous: AgentSession.State?

    public init(session: AgentSession, previous: AgentSession.State?) { self.session = session; self.previous = previous }

    /// Schalter „Wartet auf dich“ / „Ist fertig“ (`notices.herdr.blocked`/`done`, gelten für alle Quellen).
    public struct Options: Equatable, Sendable {
        public var waiting = true
        public var done = true
        public init(waiting: Bool = true, done: Bool = true) { self.waiting = waiting; self.done = done }
    }

    /// Meldung zum Wechsel: nach `waiting` „wartet auf dich“ (4), nach `done` „ist fertig“ (3); sonst oder abgeschaltet nil.
    public func notice(_ options: Options) -> Notice.Draft? {
        guard previous != session.state else { return nil }
        switch session.state {
        case .waiting where options.waiting:
            return Notice.Draft(source: session.agent, title: session.name, text: L("wartet auf dich"), priority: 4)
        case .done where options.done:
            return Notice.Draft(source: session.agent, title: session.name, text: L("ist fertig"), priority: 3)
        default:
            return nil
        }
    }
}

/// Was ein Hook meldet (`Lotse session`, Zeile `{"session": {…}}` am Socket), schon geprüft.
public struct SessionReport: Equatable, Sendable {
    public enum State: String, CaseIterable, Sendable { case working, waiting, done, idle, ended }

    public static let maxID = 128, maxRawName = 200, maxRawFolder = 1000, maxPane = 64

    public var agent: String
    public var state: State
    public var id: String
    public var name: String?
    public var folder: String?
    public var pid: Int32?
    public var pane: String?

    public init(agent: String, state: State, id: String, name: String? = nil, folder: String? = nil, pid: Int32? = nil, pane: String? = nil) {
        self.agent = agent; self.state = state; self.id = id; self.name = name; self.folder = folder; self.pid = pid; self.pane = pane
    }

    /// Kennung: 1–128 Zeichen aus `[A-Za-z0-9._:-]`.
    public static func validID(_ s: String) -> Bool {
        !s.isEmpty && s.count <= maxID && s.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._:-".unicodeScalars.contains($0)) }
    }

    /// herdr-Pane: wie eine Kennung, höchstens 64 Zeichen.
    public static func validPane(_ s: String) -> Bool { s.count <= maxPane && validID(s) }

    /// Agent: wie eine Meldungsquelle, aber ohne Ersatz (`Notice.source` machte aus Unsinn „notify“).
    public static func validAgent(_ s: String) -> Bool {
        !s.isEmpty && s.count <= Notice.maxSource && s.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || "._-".unicodeScalars.contains($0) }
    }

    public static func validPID(_ n: Int) -> Bool { (1...99_999_999).contains(n) }

    /// Strenges Format am Socket: Objekt, nur bekannte Felder mit dem richtigen Typ.
    static func parse(_ value: JSONValue) -> Result<SessionReport, NoticeSocketServer.Problem> {
        typealias P = NoticeSocketServer.Problem
        guard case .object(let o) = value else { return .failure(P(text: "session must be an object")) }
        let known: Set<String> = ["agent", "state", "id", "name", "cwd", "pid", "pane"]
        if let k = o.keys.sorted().first(where: { !known.contains($0) }) { return .failure(P(text: "unknown field \(Notice.source(k))")) }
        func string(_ k: String, max: Int) -> Result<String?, P> {
            switch o[k] {
            case nil, .null?: .success(nil)
            case .string(let s)? where s.count <= max: .success(s)
            case .string?: .failure(P(text: "\(k) too long"))
            default: .failure(P(text: "\(k) must be a string"))
            }
        }
        do {
            guard let agent = try string("agent", max: Notice.maxSource).get(), validAgent(agent) else {
                return .failure(P(text: "agent must be 1 to 24 of a-z 0-9 . _ -"))
            }
            guard let raw = try string("state", max: 16).get(), let state = State(rawValue: raw) else {
                return .failure(P(text: "state must be working, waiting, done, idle or ended"))
            }
            var pid: Int32?
            switch o["pid"] {
            case nil, .null?: break
            case .number(let n)? where n.rounded() == n && validPID(Int(n)): pid = Int32(n)
            default: return .failure(P(text: "pid must be a process id"))
            }
            let id = try string("id", max: maxID).get() ?? pid.map { "pid-\($0)" }
            guard let id, validID(id) else { return .failure(P(text: "id must be 1 to 128 of A-Z a-z 0-9 . _ : - (or give pid)")) }
            let pane = try string("pane", max: maxPane).get()
            if let pane, !validPane(pane) { return .failure(P(text: "pane is invalid")) }
            return .success(SessionReport(agent: agent, state: state, id: id, name: try string("name", max: maxRawName).get(),
                                          folder: try string("cwd", max: maxRawFolder).get(), pid: pid, pane: pane))
        } catch let p as P {
            return .failure(p)
        } catch {
            return .failure(P(text: "invalid"))
        }
    }

    /// Gegenstück zu `parse`: `{"session": {…}}` als Zeile.
    public var line: Data {
        var o: [String: JSONValue] = ["agent": .string(agent), "state": .string(state.rawValue), "id": .string(id)]
        if let name { o["name"] = .string(name) }
        if let folder { o["cwd"] = .string(folder) }
        if let pid { o["pid"] = .number(Double(pid)) }
        if let pane { o["pane"] = .string(pane) }
        return ((try? JSONValue.object(["session": .object(o)]).encoded()) ?? Data()) + Data([10])
    }
}
