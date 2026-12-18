import Foundation

/// `Lotse session --agent <a> --state working|waiting|done|idle|ended [--id …] [--name …] [--cwd …] [--pid …] [--pane …]
/// [--hook-input]`: Zustand einer Agenten-Sitzung an den laufenden Lotse (Design-Nachtrag Sitzungen), englische Ausgabe, nie
/// auf stdout. Für Hooks gedacht: läuft Lotse nicht oder lehnt er ab, Exit 0 (ein Hook soll den Agenten nie aufhalten); nur
/// falsche Aufrufe enden mit 2.
public enum SessionCommand {
    public static let maxHookInput = 64 * 1024

    public static let usage = """
        Usage: Lotse session --agent <name> --state working|waiting|done|idle|ended [--id <id>] [--name <text>] [--cwd <folder>]
                             [--pid <process id>] [--pane <herdr pane>] [--hook-input]
        Tells Lotse what a coding agent is doing (shown as a pill above the push-to-talk island and as a notice when it waits or
        is done). --hook-input reads the hook JSON from stdin (session_id, cwd). Without --id the id is pid-<pid>. Inside herdr
        the pane is taken from HERDR_PANE_ID. Prints nothing on stdout and exits 0 when Lotse is not running.

        """

    /// `stdin`: wird nur mit `--hook-input` gelesen. `environment`: für `HERDR_ENV`/`HERDR_PANE_ID`.
    public static func run(_ args: [String], stdin: () -> Data, environment: [String: String],
                           send: (SessionReport) -> NoticeSocketClient.Result) -> NotifyCommand.Output {
        if args == ["--help"] || args == ["-h"] { return NotifyCommand.Output(stdout: usage) }
        func fail(_ why: String) -> NotifyCommand.Output { NotifyCommand.Output(stderr: "\(why)\n\(usage)", code: 2) }
        var values: [String: String] = [:]
        var hookInput = false
        var i = 0
        while i < args.count {
            let key = args[i]
            if key == "--hook-input" { hookInput = true; i += 1; continue }
            guard ["--agent", "--state", "--id", "--name", "--cwd", "--pid", "--pane"].contains(key) else { return fail("Unknown option \(String(key.prefix(40))).") }
            guard i + 1 < args.count else { return fail("\(key) needs a value.") }
            values[String(key.dropFirst(2))] = args[i + 1]
            i += 2
        }
        guard let agent = values["agent"], SessionReport.validAgent(agent) else { return fail("--agent must be 1 to 24 of a-z 0-9 . _ -.") }
        guard let raw = values["state"], let state = SessionReport.State(rawValue: raw) else {
            return fail("--state must be working, waiting, done, idle or ended.")
        }
        var pid: Int32?
        if let p = values["pid"] {
            guard let n = Int(p), SessionReport.validPID(n) else { return fail("--pid must be a process id.") }
            pid = Int32(n)
        }
        var id = values["id"], folder = values["cwd"]
        if hookInput {
            let data = stdin()
            if data.count <= maxHookInput, case .object(let o)? = try? JSONValue.parse(data) {
                if id == nil, let s = o["session_id"]?.stringValue, SessionReport.validID(s) { id = s }
                if folder == nil, let c = o["cwd"]?.stringValue, c.count <= SessionReport.maxRawFolder { folder = c }
            }
        }
        if id == nil, let pid { id = "pid-\(pid)" }
        guard let id, SessionReport.validID(id) else { return fail("--id (1 to 128 of A-Z a-z 0-9 . _ : -) or --pid is required.") }
        var pane = values["pane"]
        if pane == nil, environment["HERDR_ENV"] == "1", let p = environment["HERDR_PANE_ID"], SessionReport.validPane(p) { pane = p }
        if let pane, !SessionReport.validPane(pane) { return fail("--pane is invalid.") }
        if let n = values["name"], n.count > SessionReport.maxRawName { return fail("--name is too long.") }
        if let f = folder, f.count > SessionReport.maxRawFolder { return fail("--cwd is too long.") }
        let report = SessionReport(agent: agent, state: state, id: id, name: values["name"], folder: folder, pid: pid, pane: pane)
        switch send(report) {
        case .delivered: return NotifyCommand.Output()
        case .notRunning: return NotifyCommand.Output(stderr: "Lotse is not running.\n")
        case .failed(let why): return NotifyCommand.Output(stderr: "Lotse did not take the session: \(why)\n")
        }
    }
}
