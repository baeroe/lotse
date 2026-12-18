import Foundation

/// Umgebung der Login-Shell des Nutzers (PATH von mise, pnpm usw.), damit MCP-Befehle wie im Terminal auffindbar sind.
public enum ShellEnvironment {
    public static let marker = "__LOTSE_ENV__"

    /// Alles nach der Marke ist `env -0`; Ausgaben der Startdateien davor werden verworfen.
    public static func parse(_ data: Data) -> [String: String] {
        let tag = Data((marker + "\0").utf8)
        guard let range = data.range(of: tag) else { return [:] }
        var env: [String: String] = [:]
        for entry in data[range.upperBound...].split(separator: 0, omittingEmptySubsequences: true) {
            guard let line = String(data: entry, encoding: .utf8), let eq = line.firstIndex(of: "=") else { continue }
            env[String(line[..<eq])] = String(line[line.index(after: eq)...])
        }
        return env
    }

    /// Bei Fehler, Zeitüberschreitung oder leerer Ausgabe: Umgebung des Prozesses.
    public static func capture(shell: String, timeout: Duration = .seconds(5)) async -> [String: String] {
        let fallback = ProcessInfo.processInfo.environment
        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        // Blockierendes Warten auf eigener Queue, nicht im kooperativen Pool.
        let data: Data? = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async { cont.resume(returning: run(shell: shell, seconds: seconds)) }
        }
        let env = data.map(parse) ?? [:]
        return env.isEmpty ? fallback : env
    }

    /// Startet die Shell in eigener Prozessgruppe, damit ein Timeout auch Enkelprozesse beendet.
    private static func run(shell: String, seconds: Double) -> Data? {
        // Ausgabe in eine Datei statt Pipe: ein Enkelprozess, der die Pipe offenhält, kann nichts blockieren.
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-env-\(UUID().uuidString)")
        let fd = open(out.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        defer { close(fd); unlink(out.path) }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, fd, 1)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attr, 0)

        let args = [shell, "-l", "-i", "-c", "printf \"\(marker)\\0\"; env -0"]
        var argv: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, shell, &actions, &attr, argv, environ) == 0 else { return nil }

        var status: Int32 = 0
        func reaped(_ wait: Double) -> Bool {
            let end = ContinuousClock.now + .seconds(wait)
            while true {
                if waitpid(pid, &status, WNOHANG) == pid { return true }
                if ContinuousClock.now >= end { return false }
                usleep(10_000)
            }
        }
        if reaped(seconds) {
            guard status == 0 else { return nil }
            return try? Data(contentsOf: out)
        }
        killpg(pid, SIGTERM)
        if !reaped(0.3) {
            killpg(pid, SIGKILL)
            waitpid(pid, &status, 0)
        }
        killpg(pid, SIGKILL) // Enkelprozesse, die SIGTERM ignorieren
        return nil
    }
}
