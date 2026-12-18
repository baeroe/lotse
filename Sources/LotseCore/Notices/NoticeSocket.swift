import Foundation
import os

/// Unix-Socket für `Lotse notify` (Design-Nachtrag Meldungen): `~/.lotse/state/notify.sock`, Ordner 0700, Socket 0600, nur
/// Gegenstellen mit derselben Nutzer-ID (`getpeereid`). Je Verbindung eine JSON-Zeile (`title`, `text`, `priority`, `source`,
/// `url`; höchstens `maxBytes`), Antwort `{"ok":true}` oder `{"error":"…"}`. Nie ein TCP-Port. Eine Zeile `{"claude": {…}}` ist
/// ein Hook-Ereignis von Claude Code (`Lotse hook claude`, Design-Nachtrag Leitstelle, höchstens `maxClaudeBytes`); hält der
/// Hook (`hold`), bleibt die Verbindung offen und die Antwort kommt später über den `ClaudeResponder`. Ist eine Art
/// abgeschaltet (Closure nil), antwortet der Server mit einem Fehler.
public final class NoticeSocketServer: @unchecked Sendable {
    public enum Failure: Error, Equatable {
        case pathTooLong
        /// Am Pfad liegt etwas, das kein Socket ist: bleibt unangetastet.
        case notASocket
        /// Am Pfad antwortet schon ein Server (zweite Lotse).
        case alreadyRunning
        case system(String)
    }

    public static let maxBytes = 16 * 1024
    public static let maxClaudeBytes = 160 * 1024
    public static func path(in home: LotseHome) -> URL { home.stateDirectory.appendingPathComponent("notify.sock") }

    private let path: URL
    private let onNotice: (@Sendable (Notice.Draft) -> Void)?
    private let onClaude: (@Sendable (ClaudeHookEvent, ClaudeResponder?) -> Void)?
    private let lock = NSLock()
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    /// Gerät und Inode des eigenen Sockets: beim Beenden wird nur er gelöscht, nie ein später an den Pfad gelegter.
    private var identity: (dev_t, ino_t)?
    private let queue = DispatchQueue(label: "dev.hauss.lotse.notify")
    private static let log = Logger(subsystem: "dev.hauss.lotse", category: "notices")

    /// `onClaude` bekommt bei einem haltenden Hook den `ClaudeResponder`, sonst nil (die Antwort `{"ok":true}` ist dann schon raus).
    public init(path: URL, onNotice: (@Sendable (Notice.Draft) -> Void)?,
                onClaude: (@Sendable (ClaudeHookEvent, ClaudeResponder?) -> Void)? = nil) {
        self.path = path
        self.onNotice = onNotice
        self.onClaude = onClaude
    }

    /// `sockaddr_un` für den Pfad; nil, wenn er nicht hineinpasst.
    static func address(_ path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
        }
        return addr
    }

    public func start() throws {
        guard var addr = Self.address(path.path) else { throw Failure.pathTooLong }
        let dir = path.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: dir.path) {
            do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } catch {
                throw Failure.system(error.localizedDescription)
            }
        }
        var st = stat()
        if lstat(path.path, &st) == 0 {
            guard st.st_mode & S_IFMT == S_IFSOCK else { throw Failure.notASocket }
            if NoticeSocketClient.connect(path) != nil { throw Failure.alreadyRunning }
            unlink(path.path) // verwaist: niemand hört zu
        }
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { throw Failure.system(String(cString: strerror(errno))) }
        _ = fcntl(s, F_SETFD, FD_CLOEXEC)
        // Am lauschenden Socket setzen, angenommene erben es: am angenommenen schlägt setsockopt fehl, wenn die Gegenstelle schon
        // zu ist (Probe-Verbindung), und ein write dorthin beendete sonst den Prozess (SIGPIPE).
        var one: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        // Erst 0600, dann sichtbar: gebunden wird in einem eigenen Ordner (mkdtemp, 0700) daneben, dann umbenannt (nie über etwas
        // Vorhandenes). Keine umask: sie gilt für den ganzen Prozess, andere Threads legten in dem Moment Dateien mit falschen Rechten an.
        var template = Array((dir.path + "/.nXXXXXX").utf8CString)
        guard let made = mkdtemp(&template) else {
            let message = String(cString: strerror(errno))
            close(s)
            throw Failure.system(message)
        }
        let privateDir = String(cString: made)
        defer { rmdir(privateDir) }
        let staging = privateDir + "/s"
        guard var stagingAddr = Self.address(staging) else { close(s); throw Failure.pathTooLong }
        let bound = withUnsafePointer(to: &stagingAddr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard bound == 0, chmod(staging, 0o600) == 0, listen(s, 8) == 0, renamex_np(staging, path.path, UInt32(RENAME_EXCL)) == 0 else {
            let message = String(cString: strerror(errno))
            close(s)
            unlink(staging)
            throw Failure.system(message)
        }
        _ = addr
        lstat(path.path, &st)
        let src = DispatchSource.makeReadSource(fileDescriptor: s, queue: queue)
        src.setEventHandler { [weak self] in
            let c = accept(s, nil, nil)
            guard c >= 0 else { return }
            self?.serve(c)
        }
        src.setCancelHandler { close(s) }
        lock.withLock {
            fd = s
            identity = (st.st_dev, st.st_ino)
            source = src
        }
        src.resume()
    }

    public func stop() {
        let (src, id) = lock.withLock { () -> (DispatchSourceRead?, (dev_t, ino_t)?) in
            defer { source = nil; identity = nil; fd = -1 }
            return (source, identity)
        }
        src?.cancel()
        var st = stat()
        if let id, lstat(path.path, &st) == 0, st.st_dev == id.0, st.st_ino == id.1 { unlink(path.path) }
    }

    deinit { stop() }

    private func serve(_ c: Int32) {
        var keep = false
        defer { if !keep { close(c) } }
        var one: Int32 = 1
        setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(c, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(c, &uid, &gid) == 0, uid == getuid() else {
            Self.log.error("notify.sock: Verbindung eines anderen Nutzers abgelehnt")
            return
        }
        func reply(_ s: String) { let d = Data((s + "\n").utf8); _ = d.withUnsafeBytes { write(c, $0.baseAddress, d.count) } }
        var data = Data(), buf = [UInt8](repeating: 0, count: 4096)
        while !data.contains(10) {
            let n = read(c, &buf, buf.count)
            guard n > 0 else { break }
            data.append(contentsOf: buf[..<n])
            if data.count > Self.maxClaudeBytes { reply(#"{"error":"too large"}"#); return }
        }
        guard !data.isEmpty else { return } // Probe („läuft Lotse?“) oder abgebrochen: keine Antwort
        let line = data.split(separator: 10, maxSplits: 1, omittingEmptySubsequences: false).first ?? Data()
        switch Self.message(Data(line)) {
        case .success(.notice(let draft)):
            guard line.count <= Self.maxBytes else { reply(#"{"error":"too large"}"#); return }
            guard let onNotice else { reply(#"{"error":"notices are turned off in Lotse"}"#); return }
            onNotice(draft)
            reply(#"{"ok":true}"#)
        case .success(.claude(let event)):
            guard let onClaude else { reply(#"{"error":"Claude Code sessions are turned off in Lotse"}"#); return }
            if event.hold {
                keep = true
                var forever = timeval(tv_sec: 0, tv_usec: 0)
                setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &forever, socklen_t(MemoryLayout<timeval>.size))
                onClaude(event, ClaudeResponder(fd: c))
            } else {
                reply(#"{"ok":true}"#)
                onClaude(event, nil)
            }
        case .failure(let problem):
            reply(#"{"error":""# + problem.text + #""}"#)
        }
    }

    enum Message: Equatable { case notice(Notice.Draft), claude(ClaudeHookEvent) }

    /// Meldung oder (mit einzigem Feld `claude`) Hook-Ereignis von Claude Code.
    static func message(_ data: Data) -> Result<Message, Problem> {
        if case .object(let o)? = try? JSONValue.parse(data), o.keys.contains("claude") {
            guard o.count == 1, let inner = o["claude"] else { return .failure(Problem(text: "claude must be the only field")) }
            return ClaudeHookEvent.parse(inner).map(Message.claude)
        }
        return parse(data).map(Message.notice)
    }

    /// Strenges Format: Objekt, nur bekannte Felder mit dem richtigen Typ, Titel oder Text nicht leer.
    struct Problem: Error, Equatable { let text: String }

    static func parse(_ data: Data) -> Result<Notice.Draft, Problem> {
        guard case .object(let o)? = try? JSONValue.parse(data) else { return .failure(Problem(text: "not a JSON object")) }
        let known: Set<String> = ["title", "text", "priority", "source", "url"]
        if let k = o.keys.first(where: { !known.contains($0) }) { return .failure(Problem(text: "unknown field \(Notice.source(k))")) }
        func string(_ k: String) -> Result<String?, Problem> {
            switch o[k] {
            case nil, .null?: .success(nil)
            case .string(let s)?: .success(s)
            default: .failure(Problem(text: "\(k) must be a string"))
            }
        }
        var priority: Int?
        switch o["priority"] {
        case nil, .null?: break
        case .number(let n)? where n.rounded() == n && (1...5).contains(n): priority = Int(n)
        default: return .failure(Problem(text: "priority must be 1 to 5"))
        }
        do {
            let title = try string("title").get() ?? "", text = try string("text").get() ?? ""
            guard !(title + text).allSatisfy(\.isWhitespace) else { return .failure(Problem(text: "title or text required")) }
            return .success(Notice.Draft(source: try string("source").get() ?? "", title: title, text: text, priority: priority,
                                         link: try string("url").get()))
        } catch let p as Problem {
            return .failure(p)
        } catch {
            return .failure(Problem(text: "invalid"))
        }
    }

    /// Gegenstück zu `parse`.
    static func encode(_ d: Notice.Draft) -> Data {
        var o: [String: JSONValue] = ["title": .string(d.title), "text": .string(d.text), "source": .string(d.source)]
        if let p = d.priority { o["priority"] = .number(Double(p)) }
        if let l = d.link { o["url"] = .string(l) }
        return ((try? JSONValue.object(o).encoded()) ?? Data()) + Data([10])
    }
}

/// Die offene Verbindung eines haltenden Hooks (`PermissionRequest` der Hauptsitzung). Genau eine Antwortzeile, dann zu; wird
/// der Responder freigegeben, ohne zu antworten, schließt die Verbindung (der Hook gibt `{}` aus). Merkt, wenn der Hook vorher
/// geht (Claude Code hat ihn beendet).
public final class ClaudeResponder: @unchecked Sendable {
    private let lock = NSLock()
    private var fd: Int32
    private var source: DispatchSourceRead?

    init(fd: Int32) { self.fd = fd }

    public var isOpen: Bool { lock.withLock { fd >= 0 } }

    /// Schreibt die Zeile und schließt; false, wenn die Verbindung schon zu ist.
    @discardableResult
    public func reply(_ line: String) -> Bool {
        let (c, src) = lock.withLock { () -> (Int32, DispatchSourceRead?) in
            defer { fd = -1; source = nil }
            return (fd, source)
        }
        guard c >= 0 else { return false }
        let d = Data((line + "\n").utf8)
        let n = d.withUnsafeBytes { write(c, $0.baseAddress, d.count) }
        if let src { src.cancel() } else { close(c) }
        return n == d.count
    }

    /// Meldet einmal, wenn die Gegenstelle schließt, bevor geantwortet wurde.
    public func watch(on queue: DispatchQueue, onGone: @escaping @Sendable () -> Void) {
        lock.withLock {
            guard fd >= 0, source == nil else { return }
            let c = fd
            let src = DispatchSource.makeReadSource(fileDescriptor: c, queue: queue)
            src.setEventHandler { [weak self] in
                var buf = [UInt8](repeating: 0, count: 1024)
                let n = recv(c, &buf, buf.count, MSG_DONTWAIT)
                guard n == 0 || (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK) else { return } // Überzähliges verworfen
                guard let self, self.lock.withLock({ () -> Bool in
                    guard self.fd >= 0 else { return false }
                    self.fd = -1
                    self.source = nil
                    return true
                }) else { return }
                src.cancel()
                onGone()
            }
            src.setCancelHandler { close(c) }
            source = src
            src.resume()
        }
    }

    deinit { reply(ClaudeHookReply.release) }
}

/// Seite von `Lotse notify`: eine Meldung an den laufenden Lotse.
public enum NoticeSocketClient {
    public enum Result: Equatable, Sendable {
        case delivered
        /// Kein Socket oder niemand hört zu.
        case notRunning
        case failed(String)
    }

    /// Verbundener Socket oder nil.
    static func connect(_ path: URL) -> Int32? {
        guard var addr = NoticeSocketServer.address(path.path) else { return nil }
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { return nil }
        var one: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard ok == 0 else { close(s); return nil }
        return s
    }

    /// Schickt die Bytes und liest die Antwortzeile (leer bei Fehler).
    static func exchange(_ data: Data, path: URL, timeout: Int = 2) -> String {
        guard let s = connect(path) else { return "" }
        defer { close(s) }
        var tv = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = data.withUnsafeBytes { write(s, $0.baseAddress, data.count) }
        var out = Data(), buf = [UInt8](repeating: 0, count: 1024)
        while !out.contains(10), out.count < 4096 {
            let n = read(s, &buf, buf.count)
            guard n > 0 else { break }
            out.append(contentsOf: buf[..<n])
        }
        return String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func send(_ draft: Notice.Draft, to path: URL) -> Result { send(line: NoticeSocketServer.encode(draft), to: path) }

    /// Für `Lotse hook claude`: Zeile schicken, Antwortzeile lesen (bis `timeout` Sekunden). nil: Lotse läuft nicht oder schweigt.
    public static func request(_ line: Data, path: URL, timeout: Int) -> String? {
        let answer = exchange(line, path: path, timeout: timeout)
        return answer.isEmpty ? nil : answer
    }

    static func send(line: Data, to path: URL) -> Result {
        guard let s = connect(path) else { return .notRunning }
        close(s)
        let answer = exchange(line, path: path)
        if answer == #"{"ok":true}"# { return .delivered }
        if answer.isEmpty { return .failed("no answer") }
        guard case .object(let o)? = try? JSONValue.parse(Data(answer.utf8)), let e = o["error"]?.stringValue else { return .failed("unexpected answer") }
        return .failed(e)
    }
}

/// `Lotse notify --title … --text … [--priority 1-5] [--source x] [--url …]`: englische Ausgabe; läuft Lotse nicht, Exit 0.
public enum NotifyCommand {
    public struct Output: Equatable, Sendable {
        public var stdout = "", stderr = ""
        public var code: Int32 = 0
    }

    public static let usage = """
        Usage: Lotse notify --title <text> [--text <text>] [--priority 1-5] [--source <name>] [--url <http(s) address>]
        Shows a notice in Lotse (title or text required). Priority 4 and 5 are urgent and stay in the menu until marked as done.

        """

    public static func run(_ args: [String], send: (Notice.Draft) -> NoticeSocketClient.Result) -> Output {
        if args == ["--help"] || args == ["-h"] { return Output(stdout: usage) }
        var values: [String: String] = [:]
        var i = 0
        func fail(_ why: String) -> Output { Output(stderr: "\(why)\n\(usage)", code: 2) }
        while i < args.count {
            let key = args[i]
            guard ["--title", "--text", "--priority", "--source", "--url"].contains(key) else { return fail("Unknown option \(key).") }
            guard i + 1 < args.count else { return fail("\(key) needs a value.") }
            values[String(key.dropFirst(2))] = args[i + 1]
            i += 2
        }
        let title = values["title"] ?? "", text = values["text"] ?? ""
        guard !(title + text).allSatisfy(\.isWhitespace) else { return fail("--title or --text is required.") }
        var priority: Int?
        if let p = values["priority"] {
            guard let n = Int(p), (1...5).contains(n) else { return fail("--priority must be 1 to 5.") }
            priority = n
        }
        if let u = values["url"], Notice.link(u) == nil { return fail("--url must be an http or https address without user name or password.") }
        let draft = Notice.Draft(source: values["source"] ?? "notify", title: title, text: text, priority: priority, link: values["url"])
        switch send(draft) {
        case .delivered: return Output()
        case .notRunning: return Output(stderr: "Lotse is not running; the notice was not shown.\n")
        case .failed(let why): return Output(stderr: "Lotse did not take the notice: \(why)\n", code: 1)
        }
    }
}
