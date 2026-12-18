import Foundation

/// Eine laufende Sitzung eines Coding-Agenten (Design-Nachtrag Leitstelle), im `SessionBook` aus den Quellen zusammengeführt.
/// Name und Ordner kommen von außen (Fremdinhalt): eine Zeile, Unsichtbares entfernt, gekürzt.
public struct AgentSession: Equatable, Sendable, Identifiable {
    public static let maxName = 60, maxFolder = 300

    /// Reihenfolge der Fälle = Reihenfolge in Pills, Menü und Werkzeug.
    public enum State: String, CaseIterable, Comparable, Sendable {
        /// Wartet auf eine Antwort oder Freigabe.
        case waiting
        case working
        /// Fertig, noch nicht angesehen.
        case done
        /// Bereit (Sitzung gestartet, wartet auf einen Prompt).
        case idle
        /// Zustand unbekannt.
        case unknown

        public static func < (a: State, b: State) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }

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

    public var id: String
    public var agent: String
    public var name: String
    public var folder: String?
    public var state: State
    /// Letzter Zustandswechsel.
    public var changed: Date
    /// Letztes Lebenszeichen.
    public var seen: Date
    /// Prozess des Agenten (Sprung zur Terminal-App, Aufräumen, wenn er endet).
    public var pid: Int32?
    /// Eine Zeile „was geht ab“ vom lokalen Modell (Abschnitt 8), schon bereinigt.
    public var summary: String?

    public init(id: String, agent: String, name: String, folder: String? = nil, state: State, changed: Date, seen: Date? = nil,
                pid: Int32? = nil, summary: String? = nil) {
        self.id = id; self.agent = agent; self.name = name; self.folder = folder; self.state = state; self.changed = changed
        self.seen = seen ?? changed; self.pid = pid; self.summary = summary
    }

    public static let maxID = 128

    /// Kennung: 1–128 Zeichen aus `[A-Za-z0-9._:-]`.
    public static func validID(_ s: String) -> Bool {
        !s.isEmpty && s.count <= maxID && s.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._:-".unicodeScalars.contains($0)) }
    }

    public static func validPID(_ n: Int) -> Bool { (1...99_999_999).contains(n) }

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
