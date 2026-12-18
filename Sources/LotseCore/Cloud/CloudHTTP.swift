import Foundation

/// Gemeinsames der Cloud-Clients: eine Anfrage, nur über https, ohne Cookies, Cache und Umleitungen; Fehler als
/// `LLMError.cloud`, deren Texte den Schlüssel nie enthalten.
///
/// shortcut: ohne Streaming (eine JSON-Antwort je Schritt). Lotses Antworten sind kurz und werden erst am Ende vorgelesen;
/// Streaming nachrüsten, falls die Zeit bis zum ersten Wort in der Insel stört.
enum CloudHTTP {
    /// Je Anfrage; Nachdenken auf hoher Stufe kann dauern.
    static let timeout: TimeInterval = 120

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        return URLSession(configuration: config)
    }

    /// POST mit JSON; liefert die geparste Antwort. `key` nur zum Schwärzen von Fehlertexten (steckt schon in `headers`).
    /// Bei 429 (nicht `insufficient_quota`) und 503/529 wiederholt es nach `retry` (Retry-After, sonst steigende Pausen).
    static func post(
        _ url: URL, body: JSONValue, headers: [String: String], provider: ModelProvider, model: String, key: String,
        session: URLSession, retry: CloudRetry = .app
    ) async throws -> JSONValue {
        guard url.scheme?.lowercased() == "https" else { throw LLMError.cloud(provider, .insecure) }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = try body.encoded()
        var waited = Duration.zero, attempt = 0
        while true {
            let data: Data, response: URLResponse
            do {
                (data, response) = try await session.data(for: request, delegate: NoRedirect())
            } catch let error as URLError where error.code != .cancelled {
                throw LLMError.cloud(provider, .unreachable(error.localizedDescription))
            }
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if (200..<300).contains(status) {
                do { return try JSONValue.parse(data) } catch {
                    throw LLMError.cloud(provider, .invalidResponse("no JSON"))
                }
            }
            let failure = failure(status: status, data: data, model: model, key: key)
            if failure == .rateLimited || failure == .overloaded,
               let pause = retry.pause(attempt: attempt, waited: waited, hint: retryAfter(http, data: data)) {
                try await retry.sleep(pause)
                waited += pause
                attempt += 1
                continue
            }
            throw LLMError.cloud(provider, failure)
        }
    }

    /// Status → Fehlerart. Der Text des Servers nur bei Fällen ohne eigene Meldung, geschwärzt und gekürzt; bei 401/403 nie
    /// (OpenAI nennt dort Anfang und Ende des Schlüssels).
    static func failure(status: Int, data: Data, model: String, key: String) -> CloudFailure {
        let error = errorObject(in: data)
        switch status {
        case 401, 403: return .unauthorized(status)
        case 404: return .unknownModel(model)
        case 429:
            let codes = [error?["code"]?.stringValue, error?["type"]?.stringValue].compactMap { $0 }
            return codes.contains(where: quotaCodes.contains) ? .quotaExceeded : .rateLimited
        case 503, 529: return .overloaded
        case 300..<400: return .http(status, "redirect")
        case 400 where String(decoding: data, as: UTF8.self).contains("API_KEY_INVALID"):
            return .unauthorized(status) // Gemini meldet einen falschen Schlüssel als 400
        default: return .http(status, redacted(message(in: data), key: key))
        }
    }

    /// 429, bei denen Warten nicht hilft: Guthaben, Ausgaben- oder Nutzungsgrenze erreicht (OpenAI-Fehlercodes, Stand
    /// 2026-12-17: `error.type` `insufficient_quota`, `error.code` z. B. `credit_balance_exhausted`).
    static let quotaCodes: Set<String> = [
        "insufficient_quota", "credit_balance_exhausted", "organization_spend_limit_exceeded", "project_spend_limit_exceeded",
        "api_key_spend_limit_exceeded", "organization_usage_limit_exceeded",
    ]

    /// `error` aus `{"error": {…}}` (Anthropic, OpenAI, Gemini) oder `[{"error": {…}}]` (Gemini).
    static func errorObject(in data: Data) -> JSONValue? {
        let json = try? JSONValue.parse(data)
        return json?["error"] ?? json?.arrayValue?.first?["error"]
    }

    /// Wartezeit, die der Server nennt: `retry-after-ms`, `retry-after` (Sekunden oder HTTP-Datum) oder bei Gemini
    /// `error.details[].retryDelay` („37s“).
    static func retryAfter(_ response: HTTPURLResponse?, data: Data, now: Date = Date()) -> Duration? {
        if let ms = response?.value(forHTTPHeaderField: "retry-after-ms").flatMap(Double.init), ms >= 0 {
            return .milliseconds(Int(ms.rounded(.up)))
        }
        if let value = response?.value(forHTTPHeaderField: "retry-after")?.trimmingCharacters(in: .whitespaces) {
            if let seconds = Double(value), seconds >= 0 { return .milliseconds(Int((seconds * 1000).rounded(.up))) }
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "GMT")
            f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            if let date = f.date(from: value) { return .milliseconds(max(0, Int((date.timeIntervalSince(now) * 1000).rounded(.up)))) }
        }
        for detail in errorObject(in: data)?["details"]?.arrayValue ?? [] {
            if let delay = detail["retryDelay"]?.stringValue, delay.hasSuffix("s"), let seconds = Double(delay.dropLast()), seconds >= 0 {
                return .milliseconds(Int((seconds * 1000).rounded(.up)))
            }
        }
        return nil
    }

    /// `{"error": {"message": …}}` (Anthropic, OpenAI) oder `[{"error": {…}}]` (Gemini), sonst der Anfang des Bodys.
    static func message(in data: Data) -> String {
        let error = errorObject(in: data)
        return error?["message"]?.stringValue ?? error?.stringValue ?? String(decoding: data.prefix(300), as: UTF8.self)
    }

    /// Schlüssel geschwärzt (auch wenn der Server ihn zitiert), höchstens 300 Zeichen.
    static func redacted(_ text: String, key: String) -> String {
        let clean = key.isEmpty ? text : text.replacingOccurrences(of: key, with: "***")
        return String(clean.prefix(300))
    }

    /// Medientyp nach den ersten Bytes (Bildschirmfotos sind JPEG, das Prüfstand-Bild PNG).
    static func mediaType(_ data: Data) -> String {
        let b = [UInt8](data.prefix(12))
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if b.starts(with: [0xFF, 0xD8]) { return "image/jpeg" }
        if b.starts(with: [0x47, 0x49, 0x46]) { return "image/gif" }
        if b.count >= 12, b[0...3] == [0x52, 0x49, 0x46, 0x46], b[8...11] == [0x57, 0x45, 0x42, 0x50] { return "image/webp" }
        return "image/png"
    }

    static func ms(since t: ContinuousClock.Instant) -> Int { Int((ContinuousClock.now - t) / .milliseconds(1)) }
}

/// Wiederholen bei 429 (Rate-Limit) und 503/529 (überlastet): je Versuch die Wartezeit des Servers (Retry-After), sonst die
/// nächste Pause aus `delays`; höchstens `delays.count` Wiederholungen und `maxWait` insgesamt. Nennt der Server mehr, als
/// noch Zeit ist, wird nicht gewartet. Abbrechen (Esc) unterbricht die Pause.
public struct CloudRetry: Sendable {
    public var delays: [Duration]
    public var maxWait: Duration
    public var sleep: @Sendable (Duration) async throws -> Void

    public init(delays: [Duration], maxWait: Duration, sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.delays = delays
        self.maxWait = maxWait
        self.sleep = sleep
    }

    /// App: höchstens einmal kurz, der Nutzer wartet.
    public static let app = CloudRetry(delays: [.seconds(2)], maxWait: .seconds(5))
    /// Prüfstand: 2, 4, 8, 16, 30 s, zusammen höchstens eine Minute.
    public static let bench = CloudRetry(delays: [2, 4, 8, 16, 30].map { .seconds($0) }, maxWait: .seconds(60))
    public static let none = CloudRetry(delays: [], maxWait: .zero)

    /// Pause vor Wiederholung Nummer `attempt + 1`, nil = aufgeben.
    func pause(attempt: Int, waited: Duration, hint: Duration?) -> Duration? {
        guard attempt < delays.count else { return nil }
        let pause = hint ?? delays[attempt]
        return waited + pause <= maxWait ? pause : nil
    }
}

/// Nachdenk-Stufe aus `ChatRequest.think` (`Settings.thinkValue`): Aus, Niedrig, Mittel, Hoch, An oder ein Rohwert.
enum ThinkLevel: Equatable {
    case off, low, medium, high, on
    case other(String)

    init(_ think: JSONValue) {
        switch think {
        case .bool(false): self = .off
        case .bool(true): self = .on
        case .string(let s):
            switch s.lowercased() {
            case "false", "none": self = .off
            case "true": self = .on
            case "low": self = .low
            case "medium": self = .medium
            case "high": self = .high
            default: self = .other(s.lowercased())
            }
        default: self = .off
        }
    }
}
