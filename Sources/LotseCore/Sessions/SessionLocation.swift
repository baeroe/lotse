import Foundation

/// Wo eine Claude-Sitzung läuft (Design-Nachtrag Leitstelle, Abschnitt 4): aus dem Hook (Umgebung von claude, tty von `$PPID`)
/// oder, ohne Hooks, aus der Umgebung des claude-Prozesses. Alle Werte streng geprüft, weil sie später in tmux-Argumente und
/// AppleScript-Vergleiche gehen; was nicht passt, fällt weg.
public struct SessionLocation: Equatable, Sendable {
    public var pid: Int32?
    /// `/dev/ttys012`
    public var tty: String?
    /// tmux-Socket aus `TMUX` (`<socket>,<pid>,<n>`).
    public var tmuxSocket: String?
    /// `%12`
    public var tmuxPane: String?
    /// `TERM_PROGRAM` (`ghostty`, `Apple_Terminal`, `iTerm.app`, `tmux`, …).
    public var termProgram: String?
    /// `__CFBundleIdentifier` der Terminal-App.
    public var bundleID: String?
    /// `ITERM_SESSION_ID` (`w0t1p0:<UUID>`).
    public var itermSession: String?

    public init(pid: Int32? = nil, tty: String? = nil, tmuxSocket: String? = nil, tmuxPane: String? = nil, termProgram: String? = nil,
                bundleID: String? = nil, itermSession: String? = nil) {
        self.pid = pid; self.tty = tty; self.tmuxSocket = tmuxSocket; self.tmuxPane = tmuxPane; self.termProgram = termProgram
        self.bundleID = bundleID; self.itermSession = itermSession
    }

    public var isEmpty: Bool { self == SessionLocation() }

    /// Aus einer Umgebung (Hook oder claude-Prozess); `pid`/`tty` kommen dazu.
    public static func from(environment env: [String: String], pid: Int32?, tty: String?) -> SessionLocation {
        var l = SessionLocation()
        l.pid = pid.flatMap { AgentSession.validPID(Int($0)) ? $0 : nil }
        l.tty = tty.flatMap { validTTY($0) ? $0 : nil }
        if let tmux = env["TMUX"], let socket = tmuxSocket(tmux), let pane = env["TMUX_PANE"], validPane(pane) {
            l.tmuxSocket = socket
            l.tmuxPane = pane
        }
        l.termProgram = env["TERM_PROGRAM"].flatMap { validToken($0, max: 40) ? $0 : nil }
        l.bundleID = env["__CFBundleIdentifier"].flatMap { validToken($0, max: 100) ? $0 : nil }
        l.itermSession = env["ITERM_SESSION_ID"].flatMap { validITerm($0) ? $0 : nil }
        return l
    }

    /// `/dev/ttys` + 1–4 Ziffern.
    public static func validTTY(_ s: String) -> Bool {
        guard s.hasPrefix("/dev/ttys") else { return false }
        let digits = s.dropFirst(9)
        return (1...4).contains(digits.count) && digits.allSatisfy(\.isASCIIDigit)
    }

    /// `%` + 1–6 Ziffern.
    public static func validPane(_ s: String) -> Bool {
        s.hasPrefix("%") && (1...6).contains(s.count - 1) && s.dropFirst().allSatisfy(\.isASCIIDigit)
    }

    /// Socket aus `TMUX`: alles vor den letzten zwei Kommas, absoluter Pfad ohne Steuerzeichen, höchstens 200 Zeichen.
    public static func tmuxSocket(_ tmux: String) -> String? {
        let parts = tmux.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count >= 3 else { return nil }
        let socket = parts.dropLast(2).joined(separator: ",")
        guard socket.hasPrefix("/"), socket.count <= 200, !socket.contains(".."),
              socket.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F }) else { return nil }
        return socket
    }

    static func validToken(_ s: String, max: Int) -> Bool {
        (1...max).contains(s.count) && s.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0)) }
    }

    static func validITerm(_ s: String) -> Bool {
        (1...80).contains(s.count) && s.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || ":-".unicodeScalars.contains($0)) }
    }

    // MARK: Socket-Format

    var json: JSONValue {
        var o: [String: JSONValue] = [:]
        if let pid { o["pid"] = .number(Double(pid)) }
        if let tty { o["tty"] = .string(tty) }
        if let tmuxSocket { o["tmux"] = .string(tmuxSocket) }
        if let tmuxPane { o["pane"] = .string(tmuxPane) }
        if let termProgram { o["term"] = .string(termProgram) }
        if let bundleID { o["bundle"] = .string(bundleID) }
        if let itermSession { o["iterm"] = .string(itermSession) }
        return .object(o)
    }

    /// Streng: unbekannte Felder oder ungültige Werte → nil.
    static func parse(_ value: JSONValue) -> SessionLocation? {
        guard case .object(let o) = value else { return nil }
        guard Set(o.keys).isSubset(of: ["pid", "tty", "tmux", "pane", "term", "bundle", "iterm"]) else { return nil }
        var l = SessionLocation()
        if let v = o["pid"] {
            guard case .number(let n) = v, n.rounded() == n, AgentSession.validPID(Int(n)) else { return nil }
            l.pid = Int32(n)
        }
        func text(_ k: String, _ ok: (String) -> Bool) -> String?? {
            guard let v = o[k] else { return .some(nil) }
            guard let s = v.stringValue, ok(s) else { return nil }
            return .some(s)
        }
        guard let tty = text("tty", validTTY), let socket = text("tmux", { tmuxSocket($0 + ",0,0") == $0 }),
              let pane = text("pane", validPane), let term = text("term", { validToken($0, max: 40) }),
              let bundle = text("bundle", { validToken($0, max: 100) }), let iterm = text("iterm", validITerm) else { return nil }
        guard (socket == nil) == (pane == nil) else { return nil }
        l.tty = tty; l.tmuxSocket = socket; l.tmuxPane = pane; l.termProgram = term; l.bundleID = bundle; l.itermSession = iterm
        return l
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
