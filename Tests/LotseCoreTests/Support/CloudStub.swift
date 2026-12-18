import Foundation
@testable import LotseCore

/// URLProtocol-Attrappe für die Cloud-Clients: eine Antwort je Aufruf (Status + Body), hält URL, Header und Body der letzten
/// Anfrage fest. Eigener Zustand, damit sie nicht mit `StubURLProtocol` (Ollama-Tests) kollidiert; nur in einer
/// serialisierten Suite benutzen.
final class CloudStub: URLProtocol, @unchecked Sendable {
    struct Reply {
        var status = 200
        var body = Data("{}".utf8)
        var error: URLError?
        var headers: [String: String] = [:]
    }

    private static let lock = NSLock()
    /// Antworten der Reihe nach; die letzte gilt für alle weiteren Anfragen.
    nonisolated(unsafe) private static var replies = [Reply()]
    nonisolated(unsafe) private static var requests: [(url: URL?, headers: [String: String], body: Data?)] = []

    static func session(_ reply: Reply) -> URLSession { session([reply]) }

    static func session(_ replies: [Reply]) -> URLSession {
        lock.withLock { self.replies = replies; requests = [] }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CloudStub.self]
        return URLSession(configuration: config)
    }

    static func session(json: String, status: Int = 200) -> URLSession { session(Reply(status: status, body: Data(json.utf8))) }

    static var count: Int { lock.withLock { requests.count } }
    static var url: URL? { lock.withLock { requests.last?.url } }
    static var headers: [String: String] { lock.withLock { requests.last?.headers ?? [:] } }
    static var body: JSONValue? { lock.withLock { requests.last?.body }.flatMap { try? JSONValue.parse($0) } }
    /// Bodies aller Anfragen seit `session(…)`, der Reihe nach.
    static var bodies: [JSONValue?] { lock.withLock { requests.map(\.body) }.map { $0.flatMap { try? JSONValue.parse($0) } } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                data.append(buffer, count: n)
            }
            stream.close()
            body = data
        }
        let reply = Self.lock.withLock { () -> Reply in
            Self.requests.append((request.url, request.allHTTPHeaderFields ?? [:], body))
            return Self.replies.count > 1 ? Self.replies.removeFirst() : Self.replies[0]
        }
        if let error = reply.error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
