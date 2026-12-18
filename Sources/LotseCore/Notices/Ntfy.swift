import Foundation
import os

/// Meldungen von einem ntfy-Server (https://docs.ntfy.sh/subscribe/api/): `GET <server>/<topic>/json`, je Ereignis eine
/// JSON-Zeile, nur `event == "message"` zählt. Nach einem Abbruch neu verbinden mit `since=<letzte id>` (sonst der Startzeit).
/// HTTP-Regeln wie bei den Sprach-Endpunkten: nur https, http nur im eigenen Netz, keine Anmeldedaten in der Adresse, keiner
/// Umleitung folgen, keine Cookies; Token nur aus dem Schlüsselbund.
public struct NtfyFeed: Sendable {
    public static let tokenName = "LOTSE_NTFY_TOKEN"
    public static let maxLine = 64 * 1024

    public enum Failure: Error, Equatable {
        case invalidURL
        case http(Int)
        case redirected(Int)
        case unreachable
        case lineTooLong
    }

    let server: String
    let topic: String
    let token: @Sendable () -> String?
    let deliver: @Sendable (Notice.Draft) -> Void
    let sleep: @Sendable (Duration) async -> Void
    let now: @Sendable () -> Date
    private let session: URLSession
    private static let log = Logger(subsystem: "dev.hauss.lotse", category: "notices")

    public init(server: String, topic: String, token: @escaping @Sendable () -> String?, deliver: @escaping @Sendable (Notice.Draft) -> Void,
                sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.server = server; self.topic = topic; self.token = token; self.deliver = deliver; self.sleep = sleep; self.now = now
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 120 // ntfy schickt alle 45 s ein keepalive
        config.timeoutIntervalForResource = 7 * 24 * 3600
        session = URLSession(configuration: config)
    }

    /// Topic wie bei ntfy: Buchstaben, Ziffern, `_` und `-`, höchstens 64 Zeichen.
    public static func isValidTopic(_ t: String) -> Bool { t.wholeMatch(of: /[A-Za-z0-9_\-]{1,64}/) != nil }

    /// Ziel für Vergleiche im bestätigten Stand und Anzeige: `<server>/<topic>`; nil, wenn ungültig.
    public static func target(server: String, topic: String) -> String? {
        guard isValidTopic(topic), let base = VoiceEndpoint.base(server) else { return nil }
        return VoiceEndpoint.normalized(base.absoluteString) + "/" + topic
    }

    /// `<server>/<topic>/json[?since=…]`; nil bei ungültiger Adresse oder http außerhalb des eigenen Netzes.
    public static func url(server: String, topic: String, since: String?) -> URL? {
        guard isValidTopic(topic), let base = VoiceEndpoint.base(server) else { return nil }
        if base.scheme?.lowercased() != "https", !VoiceEndpoint.isLocalNetwork(host: base.host() ?? "") { return nil }
        guard var c = URLComponents(url: base.appendingPathComponent(topic).appendingPathComponent("json"), resolvingAgainstBaseURL: false)
        else { return nil }
        if let since { c.queryItems = [URLQueryItem(name: "since", value: since)] }
        return c.url
    }

    /// Eine Zeile des Streams: id und Meldung, nur für `event == "message"`.
    public static func parse(_ line: Data, topic: String) -> (id: String, draft: Notice.Draft)? {
        guard case .object(let o)? = try? JSONValue.parse(line), o["event"]?.stringValue == "message",
              let id = o["id"]?.stringValue, isValidTopic(id) else { return nil }
        var priority: Int?
        if case .number(let p)? = o["priority"], (1...5).contains(p) { priority = Int(p) }
        let title = o["title"]?.stringValue ?? ""
        return (id, Notice.Draft(source: "ntfy", title: title.isEmpty ? topic : title, text: o["message"]?.stringValue ?? "",
                                 priority: priority, link: o["click"]?.stringValue))
    }

    public func run() async {
        var last: String?
        var since: String?
        var backoff = 1
        while !Task.isCancelled {
            guard let url = Self.url(server: server, topic: topic, since: since) else {
                Self.log.error("ntfy: Adresse ungültig oder http außerhalb des eigenen Netzes, nicht verbunden")
                return
            }
            let started = now()
            do {
                try await stream(url) { id in last = id; backoff = 1 }
            } catch is CancellationError {
                return
            } catch {
                Self.log.error("ntfy \(VoiceEndpoint.host(server), privacy: .public): \(String(describing: error), privacy: .public), neuer Versuch in \(backoff) s")
            }
            if Task.isCancelled { return }
            since = last ?? String(Int(started.timeIntervalSince1970))
            await sleep(.seconds(backoff))
            backoff = min(60, backoff * 2)
        }
    }

    /// Liest den Stream bis zum Ende; `seen` je Meldung.
    func stream(_ url: URL, seen: (String) -> Void) async throws {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpShouldHandleCookies = false
        if let token = token(), !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let bytes: URLSession.AsyncBytes, response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request, delegate: NoRedirect())
        } catch let e as URLError where e.code == .cancelled || Task.isCancelled {
            throw CancellationError()
        } catch {
            throw Failure.unreachable
        }
        defer { bytes.task.cancel() }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (300..<400).contains(status) { throw Failure.redirected(status) }
        guard status == 200 else { throw Failure.http(status) }
        var line = Data()
        do {
            for try await b in bytes {
                if b != 10 {
                    line.append(b)
                    guard line.count <= Self.maxLine else { throw Failure.lineTooLong }
                    continue
                }
                if let (id, draft) = Self.parse(line, topic: topic) {
                    seen(id)
                    deliver(draft)
                }
                line.removeAll(keepingCapacity: true)
            }
        } catch let e as Failure {
            throw e
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw Failure.unreachable
        }
    }
}
