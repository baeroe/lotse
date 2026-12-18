import Foundation
import LotseCore
import MCP
import Synchronization
import System

/// `description` für Nutzer (Reiter, lokalisiert), `model` englisch für ein Werkzeugergebnis.
struct ConnectError: Error, CustomStringConvertible {
    let description: String
    let model: String
    init(_ d: String, model: String) {
        description = d
        self.model = model
    }
}

/// Echte MCP-Verbindungen: stdio (Lotse startet den Prozess) oder Streamable HTTP (Design 5.10).
public struct SDKConnector: MCPConnecting {
    let connectTimeout: Duration

    public init(connectTimeout: Duration = .seconds(10)) { self.connectTimeout = connectTimeout }

    public func connect(_ config: MCPServerConfig, environment: [String: String]) async throws -> any MCPSession {
        let client = Client(name: "lotse", version: "0.1.0",
                            configuration: [.connectTimeout(connectTimeout), .requestTimeout(.seconds(60))])
        switch config.transport {
        case .stdio(let command, let args, let env):
            let merged = environment.merging(env) { $1 }
            let child = try ChildProcess(path: Self.find(command, path: merged["PATH"]), argv0: command, args: args, env: merged)
            do {
                try await client.connect(transport: StdioTransport(input: child.output, output: child.input))
            } catch {
                await client.disconnect()
                await child.terminate()
                let tail = child.stderrTail
                // Kann Geheimnisse enthalten: der Manager schwärzt und kürzt die Meldung, geloggt wird sie nicht.
                throw ConnectError(tail.isEmpty ? "\(error)" : L("%@ — Ausgabe: %@", "\(error)", tail),
                                   model: tail.isEmpty ? "\(error)" : "\(error) — output: \(tail)")
            }
            return SDKSession(client: client, process: child)
        case .http(let url, let headers):
            // Nur die eingetragene Adresse; die URL selbst kann Geheimnisse enthalten und steht nicht in der Meldung.
            guard let endpoint = URL(string: url), ["http", "https"].contains(endpoint.scheme?.lowercased() ?? "") else {
                throw ConnectError(L("Ungültige URL."), model: "Invalid URL.")
            }
            let origin = SameOriginGuard.origin(endpoint)
            let session = HTTPClientTransport.defaultConfiguration
            session.protocolClasses = [SameOriginGuard.self] + (session.protocolClasses ?? [])
            let transport = HTTPClientTransport(endpoint: endpoint, configuration: session, requestModifier: { request in
                for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
                request = SameOriginGuard.marked(request, origin: origin)
            })
            do { try await client.connect(transport: transport) } catch { await client.disconnect(); throw error }
            return SDKSession(client: client, process: nil)
        }
    }

    /// Absoluter Pfad wird direkt genommen, sonst die `PATH`-Einträge der übergebenen Umgebung.
    static func find(_ command: String, path: String?) throws -> String {
        if command.hasPrefix("/") { return command }
        if !command.contains("/") {
            for dir in (path ?? "").split(separator: ":") where FileManager.default.isExecutableFile(atPath: "\(dir)/\(command)") {
                return "\(dir)/\(command)"
            }
        }
        throw ConnectError(L("Befehl nicht gefunden: %@", command), model: "Command not found: \(command)")
    }
}

/// Das SDK folgt Redirects auch auf andere Ursprünge und behält dabei eigene Header (HTTPClientTransport.swift:40–58),
/// die eingesetzte Geheimnisse tragen können. Eine Anfrage, deren Ursprung nicht der eingetragene ist, wird hier abgelehnt.
final class SameOriginGuard: URLProtocol {
    static let key = "dev.hauss.lotse.origin"

    static func origin(_ url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? ""
        return "\(scheme)://\(url.host?.lowercased() ?? ""):\(url.port ?? (scheme == "https" ? 443 : 80))"
    }

    static func marked(_ request: URLRequest, origin: String) -> URLRequest {
        guard let m = (request as NSURLRequest).mutableCopy() as? NSMutableURLRequest else { return request }
        setProperty(origin, forKey: key, in: m)
        return m as URLRequest
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let allowed = property(forKey: key, in: request) as? String, let url = request.url else { return false }
        return origin(url) != allowed
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: ConnectError(L("Weiterleitung auf eine andere Adresse abgelehnt."),
                                                                 model: "Redirect to another address refused."))
    }
    override func stopLoading() {}
}

struct SDKSession: MCPSession {
    let client: Client
    let process: ChildProcess?

    init(client: Client, process: ChildProcess?) { self.client = client; self.process = process }

    func listTools() async throws -> [ToolSpec] {
        var out: [ToolSpec] = [], cursor: String?
        for _ in 0..<100 {   // Obergrenze: ein Server mit endlosen Seiten hält Lotse nicht fest
            let page = try await client.listTools(cursor: cursor)
            out += try page.tools.map {
                ToolSpec(name: $0.name, description: $0.description ?? "", parameters: try Self.convert($0.inputSchema),
                         readOnly: $0.annotations.readOnlyHint == true)
            }
            guard let next = page.nextCursor else { break }
            cursor = next
        }
        return out
    }

    func callTool(name: String, arguments: JSONValue) async throws -> ToolResult {
        let args: [String: Value]? = try arguments.objectValue.map { try $0.mapValues { try Self.convert($0) } }
        let result = try await client.callTool(name: name, arguments: args)
        var texts: [String] = [], images: [Data] = []
        for block in result.content {
            switch block {
            case .text(let t, _, _): texts.append(t)
            case .image(let data, _, _, _): images.append(data)
            default: break   // Audio, Ressourcen: in v1 nicht ans Modell
            }
        }
        return ToolResult(text: texts.joined(separator: "\n"), images: images, isError: result.isError)
    }

    func close() async {
        await client.disconnect()
        await process?.terminate()
    }

    /// `JSONValue` ↔ SDK-`Value` über ihr gemeinsames JSON.
    static func convert<T: Decodable>(_ v: some Encodable) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(v))
    }
}

/// Server-Prozess in eigener Prozessgruppe (wie `ShellEnvironment`), damit beim Schließen auch Enkel wie
/// `pnpm dlx` → `node` enden. `Process` kann keine Prozessgruppe setzen, daher `posix_spawn`.
/// Endet der Server von selbst, bleibt er bis `terminate()` ein Zombie; der Manager schließt jede Sitzung nach einem Fehler.
final class ChildProcess: Sendable {
    let pid: pid_t
    let input: FileDescriptor    // zum Server (sein stdin)
    let output: FileDescriptor   // vom Server (sein stdout)
    private let stderr: FileHandle
    private let tail = Mutex(Data())
    private let closed = Mutex(false)
    private let stderrDone = Mutex(false)
    private static let tailBytes = 2000

    init(path: String, argv0: String, args: [String], env: [String: String]) throws {
        var toChild: [Int32] = [0, 0], fromChild: [Int32] = [0, 0], errs: [Int32] = [0, 0]
        guard pipe(&toChild) == 0 else { throw ConnectError(L("Keine Pipe frei."), model: "No pipe available.") }
        guard pipe(&fromChild) == 0 else { Self.close(toChild); throw ConnectError(L("Keine Pipe frei."), model: "No pipe available.") }
        guard pipe(&errs) == 0 else { Self.close(toChild + fromChild); throw ConnectError(L("Keine Pipe frei."), model: "No pipe available.") }
        for fd in [toChild[1], fromChild[0], errs[0]] { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, toChild[0], 0)
        posix_spawn_file_actions_adddup2(&actions, fromChild[1], 1)
        posix_spawn_file_actions_adddup2(&actions, errs[1], 2)
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // CLOEXEC_DEFAULT: nur 0–2 erben, sonst hielten fremde Server unsere Pipes offen (kein EOF beim Absturz).
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attr, 0)
        var none = sigset_t()
        sigemptyset(&none)
        posix_spawnattr_setsigmask(&attr, &none)   // Worker-Threads blockieren Signale; das Kind soll SIGTERM sehen

        let argv: [UnsafeMutablePointer<CChar>?] = ([argv0] + args).map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, path, &actions, &attr, argv, envp)
        Self.close([toChild[0], fromChild[1], errs[1]])
        guard rc == 0 else {
            Self.close([toChild[1], fromChild[0], errs[0]])
            throw ConnectError(L("Befehl nicht startbar: %@ (%@)", argv0, String(cString: strerror(rc))),
                               model: "Command cannot be started: \(argv0) (\(String(cString: strerror(rc))))")
        }
        self.pid = pid
        input = FileDescriptor(rawValue: toChild[1])
        output = FileDescriptor(rawValue: fromChild[0])
        stderr = FileHandle(fileDescriptor: errs[0], closeOnDealloc: false)
        // Fehlerausgabe nur als kurzer Rest im Speicher, für die Meldung bei gescheitertem Start; nie ins Log oder Protokoll.
        // `read` statt `availableData`: das wirft bei Lesefehlern eine ObjC-Ausnahme (Absturz).
        stderr.readabilityHandler = { [weak self] h in
            var buf = [UInt8](repeating: 0, count: 4096)
            let n = read(h.fileDescriptor, &buf, buf.count)
            if n > 0 { self?.keep(Data(buf[..<n])); return }
            if n < 0, errno == EAGAIN || errno == EINTR { return }
            // EOF (alle Schreiber weg, spätestens nach dem KILL der Gruppe): nur hier schließen, nie aus terminate().
            h.readabilityHandler = nil
            try? h.close()
            self?.stderrDone.withLock { $0 = true }
        }
    }

    private func keep(_ data: Data) {
        tail.withLock { $0.append(data); if $0.count > Self.tailBytes { $0 = $0.suffix(Self.tailBytes) } }
    }

    var stderrTail: String {
        let text = tail.withLock { String(decoding: $0, as: UTF8.self) }.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(text.suffix(200))
    }

    /// stdin schließen (der Server endet von selbst), nach 2 s SIGTERM, dann SIGKILL; zuletzt die ganze Gruppe.
    func terminate() async {
        guard closed.withLock({ was in defer { was = true }; return !was }) else { return }
        try? input.close()
        try? output.close()
        if !(await reaped(within: .seconds(2))) {
            killpg(pid, SIGTERM)
            if !(await reaped(within: .milliseconds(500))) {
                killpg(pid, SIGKILL)
                _ = await reaped(within: .seconds(2))
            }
        }
        killpg(pid, SIGKILL)   // Enkel, die noch laufen
        // Bis 0,5 s auf das EOF der Fehlerausgabe warten, damit `stderrTail` vollständig ist (Start scheitert oft schneller).
        for _ in 0..<50 where !stderrDone.withLock({ $0 }) { await Self.pause() }
    }

    private func reaped(within limit: Duration) async -> Bool {
        let end = ContinuousClock.now + limit
        while true {
            var status: Int32 = 0
            let r = waitpid(pid, &status, WNOHANG)
            if r == pid || (r == -1 && errno == ECHILD) { return true }
            if ContinuousClock.now >= end { return false }
            await Self.pause()
        }
    }

    /// 10 ms warten, auch in einem abgebrochenen Task (`Task.sleep` kehrte dort sofort zurück: Dauerschleife beim Beenden).
    private static func pause() async {
        await withCheckedContinuation { c in DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(10)) { c.resume() } }
    }

    private static func close(_ fds: [Int32]) { fds.forEach { _ = Darwin.close($0) } }
}
