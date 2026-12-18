import Foundation

/// Minimaler HTTP/1.1-Server auf 127.0.0.1 (nie nach außen), eine Anfrage je Verbindung. Merkt sich jede Anfrage und lässt
/// `handler` antworten; `delay` hält die Antwort zurück (Zeitlimit-Tests). Jede Verbindung bedient ein eigener Thread: im
/// kooperativen Pool blockierten die `read`s einen der wenigen Threads, und sind alle belegt (auf einem 3-Kern-Runner reichen drei
/// synchrone Tests), antwortet der Server nicht mehr und der Client läuft in sein Zeitlimit.
final class LocalHTTPServer: @unchecked Sendable {
    struct Request: Sendable {
        var method: String
        var path: String
        var headers: [String: String] // Namen klein
        var body: Data
    }

    struct Response: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
        var delay: Duration = .zero
    }

    let port: UInt16
    private let source: DispatchSourceRead
    private let lock = NSLock()
    private var _requests: [Request] = []
    var requests: [Request] { lock.withLock { _requests } }
    var base: String { "http://127.0.0.1:\(port)" }

    init(handler: @escaping @Sendable (Request) -> Response) throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) == 0 && listen(fd, 16) == 0 && getsockname(fd, $0, &len) == 0 }
        }
        guard fd >= 0, ok else { close(fd); throw POSIXError(.EADDRNOTAVAIL) }
        port = UInt16(bigEndian: addr.sin_port)
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "local-http"))
        source.setEventHandler { [weak self] in
            let c = accept(fd, nil, nil)
            guard c >= 0 else { return }
            var one: Int32 = 1
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            Thread.detachNewThread { self?.serve(c, handler) }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
    }

    convenience init(_ response: Response) throws { try self.init { _ in response } }

    deinit { source.cancel() }

    private func serve(_ c: Int32, _ handler: @Sendable (Request) -> Response) {
        defer { close(c) }
        var data = Data(), buf = [UInt8](repeating: 0, count: 65536)
        var head = "", body = Data()
        while true {
            if let r = data.range(of: Data("\r\n\r\n".utf8)) {
                head = String(decoding: data[..<r.lowerBound], as: UTF8.self)
                let length = head.split(separator: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }
                    .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
                if data.count - r.upperBound >= length { body = Data(data[r.upperBound...].prefix(length)); break }
            }
            let n = read(c, &buf, buf.count)
            guard n > 0 else { return }
            data.append(contentsOf: buf[..<n])
        }
        let lines = head.split(separator: "\r\n").map(String.init)
        let start = lines.first?.split(separator: " ").map(String.init) ?? []
        var headers: [String: String] = [:]
        for l in lines.dropFirst() {
            guard let i = l.firstIndex(of: ":") else { continue }
            headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        let request = Request(method: start.first ?? "", path: start.count > 1 ? start[1] : "", headers: headers, body: body)
        lock.withLock { _requests.append(request) }
        let response = handler(request)
        if response.delay > .zero {
            let (seconds, atto) = response.delay.components
            Thread.sleep(forTimeInterval: Double(seconds) + Double(atto) / 1e18)
        }
        var out = "HTTP/1.1 \(response.status) X\r\nConnection: close\r\n"
        for (k, v) in response.headers { out += "\(k): \(v)\r\n" }
        let d = Data((out + "Content-Length: \(response.body.count)\r\n\r\n").utf8) + response.body
        _ = d.withUnsafeBytes { write(c, $0.baseAddress, d.count) }
    }
}
