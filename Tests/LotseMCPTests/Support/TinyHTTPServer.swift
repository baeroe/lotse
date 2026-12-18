import Foundation
import MCP

/// Minimaler HTTP/1.1-Server auf 127.0.0.1 (kein Netz nach außen), eine Anfrage je Verbindung.
/// Merkt sich jede Anfrage und lässt `handler` antworten (z. B. `StatelessHTTPServerTransport.handleRequest`). Die Anfrage liest ein
/// eigener Thread: blockierende `read`s im kooperativen Pool hielten einen der wenigen Threads fest, und sind alle belegt, antwortet
/// der Server nicht mehr.
final class TinyHTTPServer: @unchecked Sendable {
    let port: UInt16
    private let source: DispatchSourceRead
    private let lock = NSLock()
    private var _requests: [HTTPRequest] = []
    var requests: [HTTPRequest] { lock.withLock { _requests } }

    init(handler: @escaping @Sendable (HTTPRequest) async -> HTTPResponse) throws {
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
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "tiny-http"))
        source.setEventHandler { [weak self] in
            let c = accept(fd, nil, nil)
            guard c >= 0 else { return }
            var one: Int32 = 1
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))   // geschlossener Client: kein SIGPIPE
            Thread.detachNewThread {
                guard let self, let request = self.read(c) else { close(c); return }
                Task.detached { await self.respond(c, to: request, handler) }
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
    }

    convenience init(status: Int, headers: [String: String] = [:]) throws {
        try self.init { _ in HTTPResponse(statusCode: status, headers: headers) }
    }

    deinit { source.cancel() }

    /// Liest die Anfrage (blockierend) und merkt sie sich; nil, wenn die Verbindung vorher endet.
    private func read(_ c: Int32) -> HTTPRequest? {
        var data = Data(), buf = [UInt8](repeating: 0, count: 65536)
        var head = "", body = Data()
        while true {
            if let r = data.range(of: Data("\r\n\r\n".utf8)) {
                head = String(decoding: data[..<r.lowerBound], as: UTF8.self)
                let length = head.split(separator: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }
                    .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
                if data.count - r.upperBound >= length { body = Data(data[r.upperBound...].prefix(length)); break }
            }
            let n = Darwin.read(c, &buf, buf.count)
            guard n > 0 else { return nil }
            data.append(contentsOf: buf[..<n])
        }
        let lines = head.split(separator: "\r\n").map(String.init)
        let start = lines.first?.split(separator: " ").map(String.init) ?? []
        let fields = lines.dropFirst().compactMap { l -> (name: String, value: String)? in
            guard let i = l.firstIndex(of: ":") else { return nil }
            return (String(l[..<i]), l[l.index(after: i)...].trimmingCharacters(in: .whitespaces))
        }
        let request = HTTPRequest(method: start.first ?? "", headerFields: fields, body: body.isEmpty ? nil : body, path: start.count > 1 ? start[1] : nil)
        lock.withLock { _requests.append(request) }
        return request
    }

    private func respond(_ c: Int32, to request: HTTPRequest, _ handler: @Sendable (HTTPRequest) async -> HTTPResponse) async {
        defer { close(c) }
        let response = await handler(request)
        var out = "HTTP/1.1 \(response.statusCode) X\r\nConnection: close\r\n"
        for (k, v) in response.headers where k.lowercased() != "content-length" { out += "\(k): \(v)\r\n" }
        func send(_ d: Data) -> Bool { d.withUnsafeBytes { write(c, $0.baseAddress, d.count) == d.count } }
        switch response.body {
        case .empty: _ = send(Data((out + "Content-Length: 0\r\n\r\n").utf8))
        case .data(let d): _ = send(Data((out + "Content-Length: \(d.count)\r\n\r\n").utf8) + d)
        case .stream(let s):   // ohne Länge, Ende = Verbindung zu
            guard send(Data((out + "\r\n").utf8)) else { return }
            do { for try await chunk in s { guard send(chunk) else { return } } } catch {}
        }
    }
}
