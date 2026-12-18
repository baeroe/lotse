import Foundation
import os

/// Ein Skriptlauf: Datei direkt (kein `sh -c`), Arbeitsordner, Argumente, vollständige Umgebung, Zeitlimit.
public struct ScriptRequest: Equatable, Sendable {
    public var executable: String
    public var directory: String
    /// Ohne argv[0] (das ist `executable`).
    public var arguments: [String]
    /// Genau diese Umgebung, sonst nichts.
    public var environment: [String: String]
    public var timeout: Duration
    /// Nach SIGTERM so lange warten, dann SIGKILL an die Gruppe.
    public var killGrace: Duration = .seconds(2)
    public var stdoutLimit = 16 * 1024
    public var stderrLimit = 4 * 1024

    public init(executable: String, directory: String, arguments: [String], environment: [String: String], timeout: Duration) {
        self.executable = executable; self.directory = directory; self.arguments = arguments
        self.environment = environment; self.timeout = timeout
    }
}

/// Ausgang eines Skriptlaufs.
public struct ScriptOutput: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        case exited(Int32)
        case signaled(Int32)
        case timedOut
        case cancelled
    }

    public var status: Status
    /// UTF-8-sicher auf `stdoutLimit` Bytes gekürzt.
    public var stdout: String
    /// Alle Bytes, die das Skript geschrieben hat.
    public var stdoutBytes: Int
    /// Davon behalten (vor dem Dekodieren; Nullbytes und ungültiges UTF-8 ändern die Länge von `stdout`, nicht diese).
    public var stdoutKept: Int
    public var stderr: String
    public var stderrBytes: Int
    public var stderrKept: Int
    public var milliseconds: Int

    public init(status: Status, stdout: String = "", stdoutBytes: Int? = nil, stdoutKept: Int? = nil, stderr: String = "",
                stderrBytes: Int? = nil, stderrKept: Int? = nil, milliseconds: Int = 0) {
        self.status = status; self.stdout = stdout
        self.stdoutBytes = stdoutBytes ?? stdout.utf8.count; self.stdoutKept = stdoutKept ?? self.stdoutBytes
        self.stderr = stderr
        self.stderrBytes = stderrBytes ?? stderr.utf8.count; self.stderrKept = stderrKept ?? self.stderrBytes
        self.milliseconds = milliseconds
    }

    public var stdoutTruncated: Bool { stdoutBytes > stdoutKept }
    public var stderrTruncated: Bool { stderrBytes > stderrKept }
    /// Exit-Code für das Protokoll (nil: Signal, Zeitlimit, abgebrochen).
    public var exitCode: Int32? { if case .exited(let c) = status { c } else { nil } }
}

/// Führt Skripte aus (App und Prüfstand: `ProcessScriptRunner`; Tests auch mit Attrappe).
public protocol ScriptRunning: Sendable {
    /// Fehler nur, wenn das Skript gar nicht startet.
    func run(_ request: ScriptRequest) async -> Result<ScriptOutput, ScriptToolFailure>
}

/// `posix_spawn` direkt auf die Datei: eigene Prozessgruppe, stdin `/dev/null`, stdout/stderr über Pipes (begrenzt gelesen,
/// der Rest verworfen), keine geerbten Deskriptoren (`POSIX_SPAWN_CLOEXEC_DEFAULT`), Signale auf Standard. Zeitlimit oder
/// Abbruch: SIGTERM an die Gruppe, nach `killGrace` SIGKILL. Endet das Skript, bekommt der Rest seiner Gruppe SIGKILL
/// (Hintergrundprozesse laufen nicht weiter; wer die Gruppe verlässt, etwa per `setsid` oder als Daemon, entkommt dem, das
/// lässt sich mit Prozessgruppen auf macOS nicht verhindern). Danach wird höchstens noch kurz gelesen.
///
/// Liegt in Core (nur Foundation/Darwin), weil der Prüfstand dieselben Skripte über denselben Weg laufen lässt wie die App.
public struct ProcessScriptRunner: ScriptRunning {
    /// Nach dem Ende des Skripts so lange noch Ausgabe lesen.
    static let drainAfterExit: Duration = .milliseconds(300)
    private static let log = Logger(subsystem: "dev.hauss.lotse", category: "tools")

    public init() {}

    public func run(_ request: ScriptRequest) async -> Result<ScriptOutput, ScriptToolFailure> {
        let cancel = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            // Blockierendes Warten auf eigener Queue, nicht im kooperativen Pool.
            await withCheckedContinuation { cont in
                DispatchQueue.global(qos: .userInitiated).async {
                    cont.resume(returning: Self.execute(request, cancelled: { cancel.withLock { $0 } }))
                }
            }
        } onCancel: {
            cancel.withLock { $0 = true }
        }
    }

    static func execute(_ r: ScriptRequest, cancelled: () -> Bool) -> Result<ScriptOutput, ScriptToolFailure> {
        let start = ContinuousClock.now
        var outPipe: [Int32] = [-1, -1], errPipe: [Int32] = [-1, -1]
        guard pipe(&outPipe) == 0 else { return .failure(.init("Could not start the script (no pipe).")) }
        guard pipe(&errPipe) == 0 else {
            close(outPipe[0]); close(outPipe[1])
            return .failure(.init("Could not start the script (no pipe)."))
        }
        for fd in outPipe + errPipe { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
        posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2)
        posix_spawn_file_actions_addchdir(&actions, r.directory)

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attr, 0)
        var all = sigset_t(), none = sigset_t()
        sigfillset(&all)
        sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attr, &all)
        posix_spawnattr_setsigmask(&attr, &none)

        let argv: [UnsafeMutablePointer<CChar>?] = ([r.executable] + r.arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        let envp: [UnsafeMutablePointer<CChar>?] = r.environment.sorted { $0.key < $1.key }.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { envp.forEach { free($0) } }

        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, r.executable, &actions, &attr, argv, envp)
        close(outPipe[1]); close(errPipe[1])
        guard spawned == 0 else {
            close(outPipe[0]); close(errPipe[0])
            log.error("Skript nicht gestartet: \(String(cString: strerror(spawned)), privacy: .public)")
            return .failure(.init(spawned == ENOEXEC || spawned == EACCES
                ? "The script cannot be started (first line #!/bin/sh or similar is missing, or it is not executable)."
                : "The script cannot be started: \(String(cString: strerror(spawned)))."))
        }
        for fd in [outPipe[0], errPipe[0]] { _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) }

        var out = Capture(limit: r.stdoutLimit, fd: outPipe[0]), err = Capture(limit: r.stderrLimit, fd: errPipe[0])
        let deadline = start + r.timeout
        var status: ScriptOutput.Status?
        var exitedAt: ContinuousClock.Instant?
        var termAt: ContinuousClock.Instant?
        var killed = false
        var raw: Int32 = 0

        while true {
            var fds = [out, err].filter { !$0.closed }.map { pollfd(fd: $0.fd, events: Int16(POLLIN), revents: 0) }
            if !fds.isEmpty { _ = poll(&fds, nfds_t(fds.count), 10) } else { usleep(10_000) }
            out.drain(); err.drain()

            if exitedAt == nil, Self.hasExited(pid) {
                // Erst die Gruppe beenden, dann den Zombie abholen: solange er nicht abgeholt ist, gehört die Gruppen-ID
                // noch zu ihm und kann nicht an einen fremden Prozess vergeben sein.
                killpg(pid, SIGKILL)
                while waitpid(pid, &raw, 0) == -1, errno == EINTR {}
                exitedAt = .now
                if status == nil { status = Self.status(raw) }
            }
            if let exitedAt {
                if (out.closed && err.closed) || ContinuousClock.now - exitedAt > drainAfterExit { break }
                continue
            }
            let now = ContinuousClock.now
            if termAt == nil, now >= deadline || cancelled() {
                status = now >= deadline ? .timedOut : .cancelled
                killpg(pid, SIGTERM)
                termAt = now
            } else if let t = termAt, !killed, now - t >= r.killGrace {
                killpg(pid, SIGKILL)
                killed = true
            }
        }
        close(outPipe[0]); close(errPipe[0])
        let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
        return .success(ScriptOutput(status: status ?? .exited(-1), stdout: out.text, stdoutBytes: out.total, stdoutKept: out.data.count,
                                     stderr: err.text, stderrBytes: err.total, stderrKept: err.data.count, milliseconds: ms))
    }

    /// Beendet, ohne den Prozess abzuholen (`WNOWAIT`).
    private static func hasExited(_ pid: pid_t) -> Bool {
        var info = siginfo_t()
        return waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0 && info.si_pid == pid
    }

    private static func status(_ raw: Int32) -> ScriptOutput.Status {
        let signal = raw & 0x7f
        return signal == 0 ? .exited((raw >> 8) & 0xff) : .signaled(signal)
    }

    /// Liest nicht blockierend, behält höchstens `limit` Bytes, zählt alles.
    struct Capture {
        let limit: Int
        let fd: Int32
        var data = Data()
        var total = 0
        var closed = false

        init(limit: Int, fd: Int32) { self.limit = limit; self.fd = fd }

        mutating func drain() {
            guard !closed else { return }
            var chunk = [UInt8](repeating: 0, count: 16 * 1024)
            while true {
                let n = read(fd, &chunk, chunk.count)
                if n > 0 {
                    total += n
                    if data.count < limit { data.append(chunk, count: min(n, limit - data.count)) }
                    continue
                }
                if n == 0 { closed = true }
                else if errno == EINTR { continue }
                else if errno != EAGAIN { closed = true }
                return
            }
        }

        var text: String { Self.decode(data) }

        /// UTF-8 ohne ein beim Kürzen zerschnittenes Zeichen am Ende; Ungültiges wird ersetzt, Nullbytes fallen weg.
        static func decode(_ data: Data) -> String {
            let clean = Data(data.filter { $0 != 0 })
            for drop in 0...min(3, clean.count) {
                if let s = String(data: clean.dropLast(drop), encoding: .utf8) { return s }
            }
            return String(decoding: clean, as: UTF8.self)
        }
    }
}
