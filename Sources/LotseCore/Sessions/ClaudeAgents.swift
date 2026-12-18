import Foundation
import os

/// Ein Eintrag aus `claude agents --json` (Design-Nachtrag Leitstelle, Abschnitt 2), schon geprüft. Name und Ordner sind
/// Fremdinhalt und kommen hier noch roh an (das `SessionBook` bereinigt sie).
public struct ClaudeAgent: Equatable, Sendable {
    public enum Status: String, Sendable { case busy, waiting, idle, unknown }

    public var sessionID: String
    public var pid: Int32?
    public var status: Status
    /// `permission prompt` (Freigabe), `input needed` (Frage) oder anderes; nur bei `waiting`.
    public var waitingFor: String?
    public var name: String?
    public var cwd: String?
    public var startedAt: Date?

    public init(sessionID: String, pid: Int32? = nil, status: Status, waitingFor: String? = nil, name: String? = nil, cwd: String? = nil,
                startedAt: Date? = nil) {
        self.sessionID = sessionID; self.pid = pid; self.status = status; self.waitingFor = waitingFor; self.name = name; self.cwd = cwd
        self.startedAt = startedAt
    }

    /// Worauf die Sitzung laut Liste wartet.
    public var waitKind: ClaudeWait? {
        guard status == .waiting else { return nil }
        switch waitingFor {
        case "permission prompt"?: return .permission
        case "input needed"?: return .question
        default: return .other
        }
    }
}

/// Worauf eine Sitzung wartet, wenn nur die Liste es weiß.
public enum ClaudeWait: String, Equatable, Sendable { case permission, question, other }

public enum ClaudeAgents {
    static let maxEntries = 64, maxRaw = 1000

    /// Streng: ein Array von Objekten; nur `kind: "interactive"` mit gültiger `sessionId`. Einträge mit falschen Typen fallen weg,
    /// alles andere als ein Array ist nil (Ausgabe kaputt: die alte Liste bleibt).
    public static func parse(_ data: Data) -> [ClaudeAgent]? {
        guard case .array(let items)? = try? JSONValue.parse(data) else { return nil }
        var out: [ClaudeAgent] = []
        for item in items.prefix(maxEntries) {
            guard case .object(let o) = item, o["kind"]?.stringValue == "interactive",
                  let id = o["sessionId"]?.stringValue, AgentSession.validID(id) else { continue }
            func text(_ k: String) -> String? {
                guard let s = o[k]?.stringValue, !s.isEmpty else { return nil }
                return String(s.prefix(maxRaw))
            }
            var pid: Int32?
            if case .number(let n)? = o["pid"], n.rounded() == n, AgentSession.validPID(Int(n)) { pid = Int32(n) }
            var started: Date?
            if case .number(let n)? = o["startedAt"], n > 0, n < 1e15 { started = Date(timeIntervalSince1970: n / 1000) }
            let status = text("status").flatMap(ClaudeAgent.Status.init(rawValue:)) ?? .unknown
            out.append(ClaudeAgent(sessionID: id, pid: pid, status: status, waitingFor: status == .waiting ? text("waitingFor") : nil,
                                   name: text("name"), cwd: text("cwd"), startedAt: started))
        }
        return out
    }

    /// Wo `claude` liegt: erst der PATH von Lotse, dann die üblichen Orte (eine App aus dem Finder hat nur einen kurzen PATH).
    public static func locate(path: String?, home: URL, isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> String? {
        let dirs = (path ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
            + [home.appendingPathComponent(".local/bin").path, "/opt/homebrew/bin", "/usr/local/bin"]
        var seen = Set<String>()
        for dir in dirs where seen.insert(dir).inserted {
            let candidate = (dir as NSString).appendingPathComponent("claude")
            if isExecutable(candidate) { return candidate }
        }
        return nil
    }
}

/// Holt die Liste der Claude-Code-Sitzungen: beim Start, wenn sich in `~/.claude/sessions/` etwas ändert (300 ms entprellt), und
/// alle 10 s. Jede Liste geht mit dem Zeitpunkt ihres Starts an `onList` (das Buch wertet ältere Listen nicht gegen neuere Hooks).
public final class ClaudeAgentsFeed: Sendable {
    public static let interval: Duration = .seconds(10)
    public static let debounce: Duration = .milliseconds(300)
    private static let log = Logger(subsystem: "dev.hauss.lotse", category: "sessions")

    /// Liefert die Ausgabe von `claude agents --json` oder nil (claude fehlt, Fehler, Zeitlimit).
    public typealias Fetch = @Sendable () async -> Data?

    private let fetch: Fetch
    private let watchDirectory: URL?
    private let onList: @Sendable ([ClaudeAgent], Date) -> Void
    private let now: @Sendable () -> Date
    private let wake = OSAllocatedUnfairLock<AsyncStream<Void>.Continuation?>(initialState: nil)

    public init(fetch: @escaping Fetch, watchDirectory: URL?, now: @escaping @Sendable () -> Date = { Date() },
                onList: @escaping @Sendable ([ClaudeAgent], Date) -> Void) {
        self.fetch = fetch; self.watchDirectory = watchDirectory; self.now = now; self.onList = onList
    }

    /// Ein Durchgang (Tests, Start).
    public func once() async {
        let started = now()
        guard let data = await fetch() else { return }
        guard let list = ClaudeAgents.parse(data) else {
            Self.log.error("claude agents --json: unerwartete Ausgabe")
            return
        }
        onList(list, started)
    }

    /// Läuft, bis der Task abgebrochen wird.
    public func run() async {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        wake.withLock { $0 = continuation }
        let watcher = watchDirectory.flatMap { DirectoryWatcher(directory: $0) { continuation.yield() } }
        let ticker = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.interval)
                continuation.yield()
            }
        }
        defer {
            ticker.cancel()
            watcher?.cancel()
            continuation.finish()
        }
        await once()
        for await _ in stream {
            if Task.isCancelled { break }
            try? await Task.sleep(for: Self.debounce)
            await once()
        }
    }

    /// Sofort neu holen (etwa nach einem Hook-Ereignis ohne bekannte Sitzung).
    public func refresh() { _ = wake.withLock { $0?.yield() } }

    /// `claude agents --json` über `ProcessScriptRunner`: ohne Shell, 5 s, höchstens 1 MB, schlanke Umgebung.
    public static func cliFetch(claude: @escaping @Sendable () -> String?, home: URL, runner: any ScriptRunning = ProcessScriptRunner()) -> Fetch {
        {
            guard let exe = claude() else { return nil }
            let env = ProcessInfo.processInfo.environment
            var environment = ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8"]
            for k in ["USER", "LOGNAME", "TMPDIR"] { environment[k] = env[k] }
            var request = ScriptRequest(executable: exe, directory: home.path, arguments: ["agents", "--json"], environment: environment,
                                        timeout: .seconds(5))
            request.stdoutLimit = 1024 * 1024
            guard case .success(let out) = await runner.run(request), out.exitCode == 0, !out.stdoutTruncated else { return nil }
            return Data(out.stdout.utf8)
        }
    }
}

/// Dispatch-Quelle auf einem Ordner (Schreiben, Löschen, Umbenennen darin). Fehlt der Ordner, gibt es keine (die 10 s reichen).
final class DirectoryWatcher: Sendable {
    private let source: DispatchSourceFileSystemObject

    init?(directory: URL, onChange: @escaping @Sendable () -> Void) {
        let fd = open(directory.path, O_EVTONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename, .extend],
                                                           queue: DispatchQueue(label: "dev.hauss.lotse.claude-sessions"))
        source.setEventHandler(handler: onChange)
        source.setCancelHandler { close(fd) }
        source.resume()
    }

    func cancel() { source.cancel() }
}
