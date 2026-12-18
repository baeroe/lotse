import Foundation
import os

/// Ein laufender Coding-Agent als Prozess (`claude`, `codex`, `pi`).
public struct AgentProcess: Equatable, Sendable {
    public var pid: Int32
    public var ppid: Int32
    public var agent: String
    public var folder: String?

    public init(pid: Int32, ppid: Int32, agent: String, folder: String? = nil) {
        self.pid = pid; self.ppid = ppid; self.agent = agent; self.folder = folder
    }
}

/// Laufende Agenten erkennen (Design-Nachtrag Sitzungen): libproc (`proc_listallpids`, `proc_pidinfo`) und `sysctl`
/// `KERN_PROCARGS2`, ohne Shell und ohne `ps`. Nur Prozesse des eigenen Nutzers.
public enum ProcessScan {
    /// Agent zu einer Befehlszeile; nil = kein (interaktiver) Agent. Kopflose Läufe (`claude -p`, `codex exec`, `pi --mode rpc`)
    /// und Hilfsprozesse (`claude daemon`, `claude bg-…`, `codex mcp-server`) zählen nicht.
    public static func match(arguments: [String], executable: String? = nil) -> String? {
        guard let first = arguments.first else { return nil }
        var agent: String?
        var rest = Array(arguments.dropFirst())
        let base = URL(fileURLWithPath: first).lastPathComponent
        if ["claude", "codex", "pi"].contains(base) {
            agent = base
        } else if let exe = executable, exe.contains("/claude/versions/") {
            agent = "claude"
        } else if ["node", "bun"].contains(base), let script = rest.first {
            if script.hasSuffix("/bin/codex") || script.contains("@openai/codex/") || script.hasSuffix("/codex.js") { agent = "codex" }
            else if script.hasSuffix("/bin/pi") || script.contains("pi-coding-agent/") { agent = "pi" }
            rest = Array(rest.dropFirst())
        }
        guard let agent else { return nil }
        let headless: Set<String> = switch agent {
        case "claude": ["-p", "--print", "daemon", "mcp", "doctor", "update", "install", "config", "setup-token", "--version", "-v"]
        case "codex": ["exec", "e", "mcp", "mcp-server", "app-server", "login", "logout", "proto", "completion", "--version", "-V"]
        default: ["-p", "--print", "--version", "-v"]
        }
        if let sub = rest.first, headless.contains(sub) || sub.hasPrefix("bg-") { return nil }
        if rest.contains(where: { $0 == "-p" || $0 == "--print" }) { return nil }
        if agent == "pi", let i = rest.firstIndex(of: "--mode"), i + 1 < rest.count, rest[i + 1] != "tui" { return nil }
        if agent == "claude", rest.contains(where: { $0.hasPrefix("--bg-") }) { return nil }
        return agent
    }

    /// Alle Agenten-Prozesse des Nutzers; ein Prozess, über dem (Eltern-Kette) schon derselbe Agent läuft, zählt nicht.
    public static func scan(uid: uid_t = getuid()) -> [AgentProcess] {
        var found: [Int32: AgentProcess] = [:]
        var parents: [Int32: Int32] = [:]
        for pid in allPIDs() where pid > 0 {
            guard let info = bsdInfo(pid) else { continue }
            parents[pid] = Int32(info.pbi_ppid)
            guard info.pbi_uid == uid, let args = arguments(pid) else { continue }
            guard let agent = match(arguments: args.argv, executable: args.executable) else { continue }
            found[pid] = AgentProcess(pid: pid, ppid: Int32(info.pbi_ppid), agent: agent, folder: workingDirectory(pid))
        }
        return found.values.filter { p in
            var cur = p.ppid, hops = 0
            while cur > 1, hops < 32 {
                if found[cur]?.agent == p.agent { return false }
                cur = parents[cur] ?? 0
                hops += 1
            }
            return true
        }.sorted { $0.pid < $1.pid }
    }

    /// Lebt der Prozess noch (auch eines anderen Nutzers: dann `EPERM`)?
    public static func isAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    /// Eltern-Kette ab `pid` (ohne `pid`, ohne launchd), höchstens 32 Stufen; für den Sprung zur Terminal-App.
    public static func ancestors(of pid: Int32) -> [Int32] {
        var out: [Int32] = []
        var cur = pid
        while out.count < 32, let info = bsdInfo(cur) {
            let parent = Int32(info.pbi_ppid)
            guard parent > 1, parent != cur else { break }
            out.append(parent)
            cur = parent
        }
        return out
    }

    /// Prozesse dieses Nutzers mit genau diesem Namen (`pbi_comm`, höchstens 16 Zeichen), z. B. `herdr` für den Sprung zur
    /// Terminal-App einer herdr-Sitzung ohne bekannte PID.
    public static func pids(named name: String, uid: uid_t = getuid()) -> [Int32] {
        allPIDs().filter { pid in
            guard pid > 0, var info = bsdInfo(pid), info.pbi_uid == uid else { return false }
            let comm = withUnsafeBytes(of: &info.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            return comm == name
        }
    }

    // MARK: libproc

    static func allPIDs() -> [Int32] {
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(n) + 64)
        let got = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard got > 0 else { return [] }
        return Array(pids.prefix(Int(got)))
    }

    static func bsdInfo(_ pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    static func workingDirectory(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }

    /// `KERN_PROCARGS2`: argc, Pfad der Datei, Füllnullen, dann die Argumente.
    static func arguments(_ pid: Int32) -> (executable: String, argv: [String])? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        return parseProcArgs(Array(buffer.prefix(size)))
    }

    static func parseProcArgs(_ bytes: [UInt8]) -> (executable: String, argv: [String])? {
        guard bytes.count > 4 else { return nil }
        let argc = Int(bytes[0]) | Int(bytes[1]) << 8 | Int(bytes[2]) << 16 | Int(bytes[3]) << 24
        guard argc > 0, argc < 4096 else { return nil }
        var i = 4
        let exeEnd = bytes[i...].firstIndex(of: 0) ?? bytes.count
        let exe = String(decoding: bytes[i..<exeEnd], as: UTF8.self)
        i = exeEnd
        while i < bytes.count, bytes[i] == 0 { i += 1 }
        var argv: [String] = []
        while argv.count < argc, i < bytes.count {
            let end = bytes[i...].firstIndex(of: 0) ?? bytes.count
            argv.append(String(decoding: bytes[i..<end], as: UTF8.self))
            i = end + 1
        }
        return argv.isEmpty ? nil : (exe, argv)
    }
}

/// Erkennt alle 30 s laufende Agenten und trägt sie ins `SessionBook` ein; räumt dabei Hook-Sitzungen beendeter Prozesse weg.
public struct ProcessFeed: Sendable {
    public static let interval: Duration = .seconds(30)
    let book: SessionBook
    let scan: @Sendable () -> [AgentProcess]
    let alive: @Sendable (Int32) -> Bool
    let onList: @Sendable () -> Void
    let sleep: @Sendable (Duration) async -> Void

    public init(book: SessionBook, scan: @escaping @Sendable () -> [AgentProcess] = { ProcessScan.scan() },
                alive: @escaping @Sendable (Int32) -> Bool = ProcessScan.isAlive, onList: @escaping @Sendable () -> Void = {},
                sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.book = book; self.scan = scan; self.alive = alive; self.onList = onList; self.sleep = sleep
    }

    /// Einmal erkennen und eintragen.
    public func once() {
        book.processSnapshot(scan(), alive: alive)
        onList()
    }

    public func run() async {
        defer { book.processClear(); onList() }
        while !Task.isCancelled {
            once()
            await sleep(Self.interval)
        }
    }
}
