import Foundation

/// Eine laufende App, in der eine Sitzung steckt (Terminal-App).
public struct HostApp: Equatable, Sendable {
    public var pid: Int32
    public var bundleID: String

    public init(pid: Int32, bundleID: String) { self.pid = pid; self.bundleID = bundleID }
}

/// Seiteneffekte des Sprungs (App: `SystemJumpActions`, Tests: Attrappe). Nur Lese- und Fokus-Befehle: nie Tasten, nie Text.
public protocol JumpActions: Sendable {
    /// tmux: Fenster und Pane wählen; liefert tty und PID des zuletzt aktiven Clients dieser tmux-Sitzung.
    func tmuxSelect(socket: String, pane: String) async -> (tty: String?, pid: Int32?)?
    func ancestors(of pid: Int32) -> [Int32]
    func tty(of pid: Int32) -> String?
    /// Normale App mit genau dieser PID, sonst nil.
    func app(pid: Int32) async -> HostApp?
    /// Laufende App mit dieser Bundle-ID.
    func app(bundleID: String) async -> HostApp?
    /// Fenster, Tab und Split mit diesem tty nach vorn (Ghostty, Terminal, iTerm2 per AppleScript).
    func focus(_ host: HostApp, tty: String) async -> Bool
    /// Fenster der App per Bedienungshilfen heben, dessen Titel den Text enthält.
    func raise(_ host: HostApp, titleContains: String) async -> Bool
    func activate(_ host: HostApp) async -> Bool
}

/// Zur Sitzung springen (Design-Nachtrag Leitstelle, Abschnitt 4), von innen nach außen; jeder Schritt mit dem nächsten,
/// wenn er nicht greift: tmux-Pane wählen, im Terminal das tty fokussieren (auch das eines Multiplexer-Clients weiter oben
/// in der Eltern-Kette), Fenster nach Titel heben, App aktivieren.
public enum JumpLadder {
    public enum Step: String, Equatable, Sendable { case tmux, terminal, window, app }

    public struct Outcome: Equatable, Sendable {
        public var steps: [Step]
        public var host: HostApp?
        public init(steps: [Step] = [], host: HostApp? = nil) { self.steps = steps; self.host = host }
    }

    /// Terminal-Apps, die Lotse per AppleScript über das tty fokussieren kann.
    public static let scriptable: [String: String] = [
        "com.mitchellh.ghostty": "Ghostty", "com.apple.Terminal": "Terminal", "com.googlecode.iterm2": "iTerm2",
    ]

    public static func run(_ location: SessionLocation, folderName: String?, actions: any JumpActions) async -> Outcome {
        var out = Outcome()
        var start = location.pid
        var ttys: [String] = []
        if let socket = location.tmuxSocket, let pane = location.tmuxPane, let client = await actions.tmuxSelect(socket: socket, pane: pane) {
            out.steps.append(.tmux)
            if let t = client.tty { ttys.append(t) }
            if let p = client.pid { start = p }
        } else if let t = location.tty {
            ttys.append(t)
        }
        // Eltern-Kette: die erste normale App ist der Host; die ttys auf dem Weg (Multiplexer-Clients) sind weitere Kandidaten.
        var host: HostApp?
        if let start {
            for pid in [start] + actions.ancestors(of: start) {
                if let app = await actions.app(pid: pid) { host = app; break }
                if let t = actions.tty(of: pid), !ttys.contains(t) { ttys.append(t) }
            }
        }
        if host == nil, let id = location.bundleID { host = await actions.app(bundleID: id) }
        guard let host else { return out }
        out.host = host
        if scriptable[host.bundleID] != nil {
            for t in ttys where SessionLocation.validTTY(t) {
                if await actions.focus(host, tty: t) {
                    out.steps.append(.terminal)
                    _ = await actions.activate(host)
                    return out
                }
            }
        }
        if let folderName, !folderName.isEmpty, await actions.raise(host, titleContains: folderName) { out.steps.append(.window) }
        if await actions.activate(host) { out.steps.append(.app) }
        return out
    }
}
