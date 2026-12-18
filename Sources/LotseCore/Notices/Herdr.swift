import Foundation
import os

/// Ein Agent in herdr (`agent.list`): Pane, Name, Status und Ordner.
public struct HerdrAgent: Equatable, Sendable {
    public var paneID: String
    public var agent: String?
    /// Terminal-Titel ohne Spinner, sonst letzter Ordner von `cwd`, sonst der Agent.
    public var name: String
    /// `idle`, `working`, `blocked`, `done`, `unknown`.
    public var status: String?
    /// `foreground_cwd`, sonst `cwd`.
    public var folder: String?

    public init(paneID: String, agent: String?, name: String, status: String? = nil, folder: String? = nil) {
        self.paneID = paneID; self.agent = agent; self.name = name; self.status = status; self.folder = folder
    }
}

/// Zeilen-JSON über den herdr-Socket (Schema `herdr api schema`, Protokoll 22): `{"id","method","params"}` hin, `{"id","result"}`
/// bzw. `{"id","error"}` zurück, je Anfrage eine Verbindung (eine zweite Anfrage schließt sie). Nach `events.subscribe` liefert
/// die Verbindung nur noch Ereignisse.
public struct HerdrSocket: Sendable {
    public enum Failure: Error, Equatable {
        /// Kein Socket: herdr läuft nicht (oder ist nicht installiert).
        case missing
        case closed
        case protocolError(String)
    }

    public let path: URL

    public init(path: URL) { self.path = path }

    /// `HERDR_SOCKET_PATH`, sonst `~/.config/herdr/herdr.sock`.
    public static func defaultPath(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let p = environment["HERDR_SOCKET_PATH"], !p.isEmpty { return URL(fileURLWithPath: p) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/herdr/herdr.sock")
    }

    /// Offene Verbindung; liest zeilenweise mit Zeitlimit je `read` (damit ein Abbruch durchkommt).
    final class Connection: @unchecked Sendable {
        let fd: Int32
        private var buffer = Data()
        static let maxLine = 1 << 20

        init(path: URL) throws(Failure) {
            guard var addr = NoticeSocketServer.address(path.path) else { throw .missing }
            let s = socket(AF_UNIX, SOCK_STREAM, 0)
            guard s >= 0 else { throw .closed }
            var one: Int32 = 1
            setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            var tv = timeval(tv_sec: 1, tv_usec: 0)
            setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
            guard ok == 0 else { close(s); throw .missing }
            fd = s
        }

        deinit { close(fd) }

        func send(_ value: JSONValue) throws(Failure) {
            guard let data = try? value.encoded() else { throw .protocolError("encode") }
            let line = data + Data([10])
            let n = line.withUnsafeBytes { write(fd, $0.baseAddress, line.count) }
            guard n == line.count else { throw .closed }
        }

        /// Nächste Zeile; nil nach Zeitlimit ohne Zeile (noch offen). Wirft bei Ende der Verbindung.
        func nextLine() throws(Failure) -> Data? {
            while true {
                if let i = buffer.firstIndex(of: 10) {
                    let line = buffer[buffer.startIndex..<i]
                    buffer.removeSubrange(buffer.startIndex...i)
                    return Data(line)
                }
                guard buffer.count < Self.maxLine else { throw .protocolError("line too long") }
                var chunk = [UInt8](repeating: 0, count: 65536)
                let n = read(fd, &chunk, chunk.count)
                if n > 0 { buffer.append(contentsOf: chunk[..<n]); continue }
                if n < 0, errno == EAGAIN || errno == EINTR { return nil }
                throw .closed
            }
        }
    }

    /// Eine Anfrage, eine Antwort (höchstens `timeout` Sekunden).
    func request(_ method: String, _ params: [String: JSONValue] = [:], timeout: Int = 5) throws(Failure) -> JSONValue {
        let c = try Connection(path: path)
        try c.send(.object(["id": .string("lotse"), "method": .string(method), "params": .object(params)]))
        for _ in 0..<max(1, timeout) {
            guard let line = try c.nextLine() else { continue }
            guard case .object(let o)? = try? JSONValue.parse(line) else { throw .protocolError("not JSON") }
            if let result = o["result"] { return result }
            throw .protocolError(o["error"]?["message"]?.stringValue ?? "no result")
        }
        throw .protocolError("timeout")
    }

    public func listAgents() throws(Failure) -> [HerdrAgent] {
        guard case .array(let items)? = try request("agent.list")["agents"] else { throw .protocolError("agent_list") }
        return items.compactMap { a in
            guard let pane = a["pane_id"]?.stringValue else { return nil }
            let agent = a["agent"]?.stringValue
            let title = (a["terminal_title_stripped"]?.stringValue ?? "").trimmingCharacters(in: .whitespaces)
            let path = a["foreground_cwd"]?.stringValue ?? a["cwd"]?.stringValue
            let folder = path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
            let name = [title, folder, agent ?? ""].first { !$0.isEmpty } ?? pane
            return HerdrAgent(paneID: pane, agent: agent, name: name, status: a["agent_status"]?.stringValue, folder: path)
        }
    }

    /// Holt das Pane in herdr nach vorn (`pane.focus`); die Terminal-App bringt der Aufrufer selbst nach vorn.
    public func focus(pane: String) throws(Failure) {
        _ = try request("pane.focus", ["pane_id": .string(pane)])
    }

    /// Abo: Statuswechsel je Pane (das Schema verlangt `pane_id`) und neue/geschlossene Panes bzw. Agenten (dann neu abonnieren).
    func subscribe(panes: [String]) throws(Failure) -> Connection {
        let subs: [JSONValue] = panes.map { .object(["type": .string("pane.agent_status_changed"), "pane_id": .string($0)]) }
            + ["pane.agent_detected", "pane.created", "pane.closed"].map { .object(["type": .string($0)]) }
        let c = try Connection(path: path)
        try c.send(.object(["id": .string("lotse-sub"), "method": .string("events.subscribe"), "params": .object(["subscriptions": .array(subs)])]))
        for _ in 0..<5 {
            guard let line = try c.nextLine() else { continue }
            guard case .object(let o)? = try? JSONValue.parse(line) else { throw .protocolError("not JSON") }
            if o["result"]?["type"]?.stringValue == "subscription_started" { return c }
            throw .protocolError(o["error"]?["message"]?.stringValue ?? "subscribe")
        }
        throw .protocolError("timeout")
    }

    /// Ein Ereignis des Abos.
    public enum Event: Equatable, Sendable {
        case status(paneID: String, agent: String?, status: String)
        /// Panes oder Agenten haben sich geändert: neu auflisten und abonnieren.
        case changed
        case other
    }

    /// `{"event":"pane.agent_status_changed","data":{"agent":"claude","agent_status":"blocked","pane_id":"w2:p2E",…}}`;
    /// `pane_created`, `pane_closed`, `pane_agent_detected` (bzw. mit Punkt) → `changed`.
    public static func event(_ line: Data) -> Event {
        guard case .object(let o)? = try? JSONValue.parse(line), let kind = o["event"]?.stringValue else { return .other }
        let data = o["data"]
        if kind == "pane.agent_status_changed" || kind == "pane_agent_status_changed" {
            guard let pane = data?["pane_id"]?.stringValue, let status = data?["agent_status"]?.stringValue else { return .other }
            return .status(paneID: pane, agent: data?["agent"]?.stringValue, status: status)
        }
        let normalized = kind.replacingOccurrences(of: ".", with: "_")
        return ["pane_created", "pane_closed", "pane_agent_detected"].contains(normalized) ? .changed : .other
    }
}

/// Sitzungen aus herdr (Design-Nachtrag Sitzungen): Liste und Statuswechsel gehen ins `SessionBook`, jeder Wechsel einer Sitzung
/// an `onChange` (daraus macht der Aufrufer die Meldung), jede neue Liste an `onList`. Läuft, bis der Task endet; fehlt herdr,
/// wird still alle 60 s neu versucht, sonst mit Backoff 1 s … 60 s. Ohne Verbindung fallen die herdr-Sitzungen weg.
public struct HerdrFeed: Sendable {
    let socket: HerdrSocket
    let book: SessionBook
    let onChange: @Sendable (SessionChange) -> Void
    let onList: @Sendable () -> Void
    /// Warten zwischen Versuchen (Tests verkürzen es).
    let sleep: @Sendable (Duration) async -> Void
    private static let log = Logger(subsystem: "dev.hauss.lotse", category: "notices")

    public init(socket: HerdrSocket, book: SessionBook, onChange: @escaping @Sendable (SessionChange) -> Void,
                onList: @escaping @Sendable () -> Void = {},
                sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.socket = socket; self.book = book; self.onChange = onChange; self.onList = onList; self.sleep = sleep
    }

    public func run() async {
        var backoff = 1
        var missingLogged = false
        defer { book.herdrClear(); onList() }
        while !Task.isCancelled {
            let socket = socket
            // Blockierendes Lesen auf eigenem Thread: auch `Task.detached` läuft im kooperativen Pool (so viele Threads wie Kerne)
            // und hielte dort für die ganze Sitzung einen Thread fest. Der Abbruch reicht über `stop` bis in die Sitzung.
            let stop = OSAllocatedUnfairLock(initialState: false)
            let outcome = await withTaskCancellationHandler {
                await withCheckedContinuation { (done: CheckedContinuation<HerdrSocket.Failure?, Never>) in
                    Thread.detachNewThread {
                        do throws(HerdrSocket.Failure) {
                            try self.session(socket, stopped: { stop.withLock { $0 } })
                            done.resume(returning: nil)
                        } catch {
                            done.resume(returning: error)
                        }
                    }
                }
            } onCancel: { stop.withLock { $0 = true } }
            if Task.isCancelled { return }
            switch outcome {
            case nil:
                backoff = 1  // Abo endete regulär (Panes geändert): gleich neu
                await sleep(.milliseconds(300))
            case .missing?:
                book.herdrClear()
                onList()
                if !missingLogged { Self.log.info("herdr nicht gefunden, neuer Versuch alle 60 s"); missingLogged = true }
                await sleep(.seconds(60))
            case let failure?:
                missingLogged = false
                book.herdrClear()
                onList()
                Self.log.error("herdr: \(String(describing: failure), privacy: .public), neuer Versuch in \(backoff) s")
                await sleep(.seconds(backoff))
                backoff = min(60, backoff * 2)
            }
        }
    }

    /// Auflisten, abonnieren, Ereignisse lesen, bis sich Panes ändern (regulär zurück) oder die Verbindung endet (wirft).
    /// Blockiert (1-s-Lesezeitlimit); prüft dazwischen `stopped`.
    func session(_ socket: HerdrSocket, stopped: () -> Bool) throws(HerdrSocket.Failure) {
        let agents = try socket.listAgents()
        var panes = Set(agents.map(\.paneID))
        book.herdrSnapshot(agents)
        onList()
        let sub = try socket.subscribe(panes: panes.sorted())
        while !stopped() {
            guard let line = try sub.nextLine() else { continue }
            switch HerdrSocket.event(line) {
            case .changed: return
            case .other: break
            case .status(let pane, let agent, let status):
                // Unbekanntes Pane: neu auflisten (Name, Ordner), der neue Eintrag ohne Zustand, damit das Ereignis ein Wechsel bleibt.
                if !panes.contains(pane), let fresh = try? socket.listAgents() {
                    book.herdrSnapshot(fresh, statesForNew: false)
                    panes = Set(fresh.map(\.paneID))
                }
                if let change = book.herdrStatus(pane: pane, agent: agent, status: status) { onChange(change) }
                onList()
            }
        }
    }
}
