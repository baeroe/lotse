import Foundation
@testable import LotseCore

/// Liefert vorgegebene Antworten in frei wählbaren Stücken und hält den gesendeten Body fest.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Reply {
        var status = 200
        var chunks: [Data] = []
        var error: URLError?
        /// Nach den Stücken nicht beenden.
        var hang = false
        /// Nach den Stücken mit Fehler abbrechen.
        var failAfterChunks: URLError?
    }

    nonisolated(unsafe) private static var reply = Reply()
    nonisolated(unsafe) private static var lastBody: Data?
    nonisolated(unsafe) private static var lastPath: String?
    nonisolated(unsafe) private static var stops = 0
    private static let lock = NSLock()

    static func session(_ reply: Reply) -> URLSession {
        lock.withLock { self.reply = reply; lastBody = nil; lastPath = nil; stops = 0 }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: config)
    }

    static var sentBody: JSONValue? { lock.withLock { lastBody }.flatMap { try? JSONValue.parse($0) } }
    static var stopCount: Int { lock.withLock { stops } }
    static var sentPath: String? { lock.withLock { lastPath } }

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
            Self.lastBody = body
            Self.lastPath = request.url?.path
            return Self.reply
        }
        if let error = reply.error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in reply.chunks { client?.urlProtocol(self, didLoad: chunk) }
        if let error = reply.failAfterChunks {
            client?.urlProtocol(self, didFailWithError: error)
        } else if !reply.hang {
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() { Self.lock.withLock { Self.stops += 1 } }
}
