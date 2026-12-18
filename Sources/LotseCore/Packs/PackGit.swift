import Foundation

/// Holt ein Paket mit dem `git`-CLI (V2 Aufgabe 11): neuer, leerer Ordner, `fetch --depth 1` genau eines Refs, `checkout` des
/// geholten Commits. Nichts aus dem Paket läuft dabei:
/// - keine Hooks (`core.hooksPath=/dev/null`, `init --template=` ohne Vorlagen), kein fsmonitor;
/// - keine Submodule, keine Filter aus fremder Konfiguration (keine System- und Nutzer-Konfiguration: `GIT_CONFIG_NOSYSTEM`,
///   `GIT_CONFIG_GLOBAL=/dev/null`; git-lfs ist dort eingetragen, also auch kein LFS), `GIT_LFS_SKIP_SMUDGE`;
/// - nur die Protokolle https und file; keine Anmeldedaten, keine Rückfrage (`GIT_TERMINAL_PROMPT=0`, kein Credential-Helper);
/// - schlanke Umgebung (PATH, HOME, LANG), Zeitlimit je Befehl, eigene Prozessgruppe (`ProcessScriptRunner`);
/// - höchstens `maxBytes` im Ordner: wächst er darüber, bricht git ab (geprüft, während git läuft, und danach).
public struct PackGit: Sendable {
    public static let defaultExecutable = "/usr/bin/git"

    public let executable: String
    public let timeout: Duration
    /// Höchstgröße des Checkouts samt `.git`.
    public let maxBytes: Int

    public init(executable: String = PackGit.defaultExecutable, timeout: Duration = .seconds(120), maxBytes: Int = 50 * 1024 * 1024) {
        self.executable = executable; self.timeout = timeout; self.maxBytes = maxBytes
    }

    /// Vor jedem Befehl.
    static let safety: [String] = [
        "-c", "core.hooksPath=/dev/null",
        "-c", "core.fsmonitor=false",
        "-c", "core.symlinks=true",
        "-c", "protocol.allow=never",
        "-c", "protocol.https.allow=always",
        "-c", "protocol.file.allow=always",
        "-c", "submodule.recurse=false",
        "-c", "transfer.fsckObjects=true",
        "-c", "credential.helper=",
        "-c", "advice.detachedHead=false",
        "-c", "init.defaultBranch=main",
    ]

    /// Genau diese Umgebung, sonst nichts.
    static func environment() -> [String: String] {
        [
            "PATH": "/usr/bin:/bin",
            "HOME": NSTemporaryDirectory(),
            "LANG": "C",
            "LC_ALL": "C",
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_TERMINAL_PROMPT": "0",
            "GIT_ASKPASS": "/usr/bin/false",
            "SSH_ASKPASS": "/usr/bin/false",
            "GIT_LFS_SKIP_SMUDGE": "1",
            "GIT_PROTOCOL_FROM_USER": "0",
        ]
    }

    /// `git <safety> <args>` in `dir`; stdout bei Exit 0, sonst Fehler mit dem Ende von stderr.
    @discardableResult
    func run(_ args: [String], in dir: URL) throws(HomeEditor.Failure) -> String {
        var request = ScriptRequest(executable: executable, directory: dir.path, arguments: Self.safety + args,
                                    environment: Self.environment(), timeout: timeout)
        request.stdoutLimit = 64 * 1024
        request.stderrLimit = 8 * 1024
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw .text("git fehlt unter %@ (installiere die Xcode Command Line Tools).", executable)
        }
        // Größe höchstens alle 250 ms messen (der Runner fragt alle 10 ms).
        var nextCheck = ContinuousClock.now, tooLarge = false
        let output = ProcessScriptRunner.execute(request, cancelled: {
            guard ContinuousClock.now >= nextCheck else { return false }
            nextCheck = ContinuousClock.now + .milliseconds(250)
            tooLarge = Self.size(of: dir, above: maxBytes)
            return tooLarge
        })
        switch output {
        case .failure(let e):
            throw .text("git ließ sich nicht starten: %@", e.message)
        case .success(let out):
            if tooLarge || Self.size(of: dir, above: maxBytes) { throw tooLargeFailure }
            switch out.status {
            case .exited(0): return out.stdout
            case .timedOut: throw .text("git hat zu lange gebraucht (mehr als %lld s); nichts wurde installiert.", Int(timeout.components.seconds))
            default:
                let detail = out.stderr.split(separator: "\n").suffix(3).joined(separator: " ").trimmingCharacters(in: .whitespaces)
                throw .text("git %@ ist fehlgeschlagen: %@", args.first ?? "", ForeignText.line(detail.isEmpty ? "exit \(out.exitCode ?? -1)" : detail, limit: 300))
            }
        }
    }

    var tooLargeFailure: HomeEditor.Failure {
        .text("Das Repo ist zu groß (mehr als %lld MB); nichts wurde installiert.", maxBytes / 1024 / 1024)
    }

    /// Liegen in `dir` (ohne Verknüpfungen zu verfolgen) mehr als `limit` Bytes?
    static func size(of dir: URL, above limit: Int) -> Bool {
        guard let walk = FileManager.default.enumerator(atPath: dir.path) else { return false }
        var total = 0
        while let item = walk.nextObject() as? String {
            var st = stat()
            guard lstat(dir.path + "/" + item, &st) == 0 else { continue }
            total += Int(st.st_size)
            if total > limit { return true }
        }
        return false
    }

    /// Holt `ref` (nil: Standard-Branch) aus `url` in den neuen Ordner `dir` und checkt ihn aus. Liefert den Commit (40 Hex).
    /// Ein kurzer Commit (7–39 Hex) wird ohne `--depth` geholt, weil der Server nur ganze Namen auflöst.
    public func checkout(url: String, ref: String?, into dir: URL) throws(HomeEditor.Failure) -> String {
        do throws(SafeFS.Failure) { try SafeFS.makeDirectory(dir.path) } catch {
            throw .text("%@ konnte nicht angelegt werden: %@", english: [dir.lastPathComponent, error.text],
                        localized: [dir.lastPathComponent, error.localizedText])
        }
        try run(["init", "-q", "--template=", "."], in: dir)
        let shortCommit = ref.map { $0.wholeMatch(of: /[0-9a-fA-F]{7,39}/) != nil } ?? false
        if shortCommit, let ref {
            try run(["fetch", "-q", "--no-tags", "--no-recurse-submodules", "--", url, "+refs/heads/*:refs/remotes/origin/*"], in: dir)
            try run(["checkout", "-q", "--detach", ref + "^{commit}", "--"], in: dir)
        } else {
            try run(["fetch", "-q", "--depth", "1", "--no-tags", "--no-recurse-submodules", "--", url, ref ?? "HEAD"], in: dir)
            try run(["checkout", "-q", "--detach", "FETCH_HEAD", "--"], in: dir)
        }
        let commit = try run(["rev-parse", "HEAD"], in: dir).trimmingCharacters(in: .whitespacesAndNewlines)
        guard commit.wholeMatch(of: /[0-9a-f]{40}|[0-9a-f]{64}/) != nil else { throw .text("git hat keinen Commit geliefert.") }
        return commit
    }
}
