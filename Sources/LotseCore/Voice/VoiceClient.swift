import Foundation
import os

/// Fehler eines OpenAI-kompatiblen Sprach-Endpunkts. Texte nennen Host und Status, nie Schlüssel oder Inhalte.
public enum VoiceEndpointError: Error, Equatable, Sendable {
    /// Adresse leer oder ungültig (nur http/https mit Host, ohne Anmeldedaten).
    case invalidURL
    case tooLarge(bytes: Int, max: Int)
    case timedOut
    case unreachable(String)
    /// Umleitung (3xx): Lotse folgt keiner, auch nicht zum selben Host.
    case redirected(status: Int)
    case http(status: Int, message: String)
    case badResponse
    /// API-Schlüssel im Schlüsselbund vorhanden, aber nicht lesbar (z. B. gesperrt).
    case keyUnreadable(String)
    /// API-Schlüssel vorhanden, die Adresse ist aber http zu einem Host außerhalb des eigenen Netzes: nichts gesendet.
    case insecureKey(String)
}

/// Spracherkennung (`/v1/audio/transcriptions`) und Sprachausgabe (`/v1/audio/speech`) über einen OpenAI-kompatiblen Server.
/// Ohne Cookies, Cache und gespeicherte Anmeldedaten, folgt keiner Umleitung, Zeitlimit je Anfrage; der API-Schlüssel kommt nur
/// aus dem Schlüsselbund (`key`), nie aus settings.json, und steht in keinem Log.
public struct VoiceClient: Sendable {
    public static let timeout: TimeInterval = 30
    /// Größte Aufnahme (16 kHz, 16 Bit mono: gut 5 Minuten).
    public static let maxUploadBytes = 10 * 1024 * 1024
    public static let maxReplyBytes = 64 * 1024
    public static let maxAudioBytes = 20 * 1024 * 1024
    /// Mehr Text schickt Lotse nicht zum Vorlesen (OpenAI-Grenze).
    public static let maxSpeechCharacters = 4096
    /// Konten im Schlüsselbund (Dienst `dev.hauss.lotse`, Secret-Namensregel).
    public static let sttKeyName = "LOTSE_STT_KEY"
    public static let ttsKeyName = "LOTSE_TTS_KEY"

    private let session: URLSession
    private let timeout: TimeInterval
    /// Liest ein Secret (nil: keins); wirft, wenn es nicht lesbar ist.
    private let key: @Sendable (String) throws -> String?
    private let logger = Logger(subsystem: "dev.hauss.lotse", category: "voice")

    public init(timeout: TimeInterval = VoiceClient.timeout, session: URLSession? = nil, key: @escaping @Sendable (String) throws -> String?) {
        self.timeout = timeout
        self.key = key
        if let session { self.session = session; return }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        self.session = URLSession(configuration: config)
    }

    // MARK: Spracherkennung

    /// Lädt die Aufnahme (WAV) hoch und liefert den erkannten Text. `prompt`: eigene Wörter als Hinweis (`WordList.prompt`).
    public func transcribe(wav: Data, settings: VoiceSettings.STT, language: String, prompt: String = "") async throws -> String {
        guard let url = VoiceEndpoint.url(settings.url, path: VoiceEndpoint.transcriptionsPath) else { throw VoiceEndpointError.invalidURL }
        guard wav.count <= Self.maxUploadBytes else { throw VoiceEndpointError.tooLarge(bytes: wav.count, max: Self.maxUploadBytes) }
        let request = Self.transcriptionRequest(
            wav: wav, url: url, model: settings.model, language: VoiceEndpoint.languageCode(language), prompt: prompt,
            key: try apiKey(Self.sttKeyName, for: url), boundary: "LotseBoundary-\(UUID().uuidString)", timeout: timeout)
        let (status, body) = try await send(request, limit: Self.maxReplyBytes)
        return try Self.parseTranscription(status: status, body: body)
    }

    /// Erreicht kein Fenster von 100 ms diesen Effektivwert (RMS, rund -42 dBFS), gilt eine Aufnahme als still und geht nicht
    /// hinaus (Whisper erfindet bei Stille gern Sätze). RMS statt Spitze: ein einzelnes Knacken zählt nicht als Sprache.
    public static let silenceRMS: Float = 0.008
    static let silenceWindow = WAV.sampleRate / 10

    /// Still, wenn kein Fenster von `silenceWindow` Samples `silenceRMS` erreicht.
    public static func isSilent(_ samples: [Float]) -> Bool {
        var start = 0
        while start < samples.count {
            let end = min(samples.count, start + silenceWindow)
            let loud = samples[start..<end].withUnsafeBufferPointer { AudioLevel.rms($0) >= silenceRMS }
            if loud { return false }
            start = end
        }
        return true
    }

    /// Aufnahme (Float-Samples, 16 kHz mono) als WAV hochladen. `overflowed`: die Aufnahme wurde wegen der Größengrenze
    /// abgeschnitten. Stille liefert "" ohne Anfrage.
    public func transcribe(samples: [Float], overflowed: Bool, settings: VoiceSettings.STT, language: String,
                           prompt: String = "") async throws -> String {
        if overflowed { throw VoiceEndpointError.tooLarge(bytes: WAV.headerBytes + samples.count * 2, max: Self.maxUploadBytes) }
        guard !Self.isSilent(samples) else { return "" }
        return try await transcribe(wav: WAV.encode(WAV.pcm16(samples)), settings: settings, language: language, prompt: prompt)
    }

    /// Größte Aufnahme in Samples (16 kHz).
    public static var maxSamples: Int { WAV.maxSamples(forBytes: maxUploadBytes) }

    public static func transcriptionRequest(wav: Data, url: URL, model: String, language: String, prompt: String = "", key: String?,
                                            boundary: String, timeout: TimeInterval) -> URLRequest {
        var r = baseRequest(url, key: key, timeout: timeout)
        r.setValue(Multipart.contentType(boundary: boundary), forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        var fields: [(name: String, value: String)] = [("model", model)]
        if !language.isEmpty { fields.append(("language", language)) }
        if !prompt.isEmpty { fields.append(("prompt", prompt)) }
        fields.append(("response_format", "json"))
        r.httpBody = Multipart.body(MultipartFile(field: "file", filename: "audio.wav", contentType: "audio/wav", data: wav),
                                    fields: fields, boundary: boundary)
        return r
    }

    /// `{"text": "…"}`; sonst der Fehler aus dem Körper (`{"error":{"message":…}}`, `{"error":"…"}`, `{"detail":…}` oder Text).
    public static func parseTranscription(status: Int, body: Data) throws -> String {
        try check(status: status, body: body)
        guard case .object(let o)? = try? JSONValue.parse(body), case .string(let text)? = o["text"] else {
            throw VoiceEndpointError.badResponse
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Sprachausgabe

    /// Liefert die Audiodaten (WAV) zum Text.
    public func speech(text: String, settings: VoiceSettings.TTS) async throws -> Data {
        guard let url = VoiceEndpoint.url(settings.url, path: VoiceEndpoint.speechPath) else { throw VoiceEndpointError.invalidURL }
        let request = Self.speechRequest(text: text, url: url, model: settings.model, voice: settings.voice,
                                         key: try apiKey(Self.ttsKeyName, for: url), timeout: timeout)
        let (status, body) = try await send(request, limit: Self.maxAudioBytes + 1)
        try Self.check(status: status, body: body)
        guard body.count <= Self.maxAudioBytes else { throw VoiceEndpointError.tooLarge(bytes: body.count, max: Self.maxAudioBytes) }
        guard !body.isEmpty else { throw VoiceEndpointError.badResponse }
        return body
    }

    public static func speechRequest(text: String, url: URL, model: String, voice: String, key: String?, timeout: TimeInterval) -> URLRequest {
        var r = baseRequest(url, key: key, timeout: timeout)
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: JSONValue = .object([
            "model": .string(model), "voice": .string(voice), "input": .string(String(text.prefix(maxSpeechCharacters))),
            "response_format": .string("wav"),
        ])
        r.httpBody = try? body.encoded()
        return r
    }

    // MARK: Gemeinsam

    private static func baseRequest(_ url: URL, key: String?, timeout: TimeInterval) -> URLRequest {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        r.httpMethod = "POST"
        r.httpShouldHandleCookies = false
        if let key, !key.isEmpty { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        return r
    }

    /// Schlüssel aus dem Schlüsselbund; über http nur zu einem Host im eigenen Netz, sonst wird nichts gesendet.
    private func apiKey(_ name: String, for url: URL) throws -> String? {
        let value: String?
        do { value = try key(name) } catch { throw VoiceEndpointError.keyUnreadable(name) }
        guard let value, !value.isEmpty else { return nil }
        if url.scheme?.lowercased() != "https", !VoiceEndpoint.isLocalNetwork(host: url.host() ?? "") {
            throw VoiceEndpointError.insecureKey(name)
        }
        return value
    }

    /// Status und höchstens `limit` Bytes der Antwort; Zeitlimit, Netzfehler und Umleitungen als `VoiceEndpointError`.
    private func send(_ request: URLRequest, limit: Int) async throws -> (Int, Data) {
        do {
            return try await LimitedBody.fetch(request, session: session, limit: limit)
        } catch let e as URLError where e.code == .timedOut {
            throw VoiceEndpointError.timedOut
        } catch let e as URLError where e.code == .cancelled || Task.isCancelled {
            throw CancellationError() // Sprechtaste, Esc oder Fenster zu: kein Fehler
        } catch let e as URLError {
            logger.error("Sprach-Endpunkt \(request.url?.host() ?? "?", privacy: .public): \(e.code.rawValue)")
            throw VoiceEndpointError.unreachable(e.localizedDescription)
        }
    }

    static func check(status: Int, body: Data) throws {
        if (300..<400).contains(status) { throw VoiceEndpointError.redirected(status: status) }
        guard (200..<300).contains(status) else { throw VoiceEndpointError.http(status: status, message: errorMessage(body)) }
    }

    /// Fehlertext aus dem Körper, eine Zeile, höchstens 120 Zeichen, unsichtbare Zeichen sichtbar.
    static func errorMessage(_ body: Data) -> String {
        var text: String?
        if case .object(let o)? = try? JSONValue.parse(body) {
            switch o["error"] {
            case .object(let e)?: text = e["message"]?.stringValue
            case .string(let s)?: text = s
            default: break
            }
            if text == nil { text = o["detail"]?.stringValue ?? o["message"]?.stringValue }
        }
        if text == nil { text = String(decoding: body.prefix(1024), as: UTF8.self) }
        let flat = (text ?? "").split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return ChangeText.visible(flat.count > 120 ? flat.prefix(119) + "…" : flat)
    }
}

extension VoiceEndpointError {
    /// Ausgang fürs Messprotokoll, ohne Text vom Server.
    public var traceStatus: String {
        switch self {
        case .invalidURL: "invalid-url"
        case .tooLarge: "too-large"
        case .timedOut: "timeout"
        case .unreachable: "unreachable"
        case .redirected(let s): "redirect \(s)"
        case .http(let s, _): "http \(s)"
        case .badResponse: "bad-response"
        case .keyUnreadable: "key-unreadable"
        case .insecureKey: "insecure-key"
        }
    }
}

/// Fertiger Text für die Insel (Spracherkennung gescheitert); `SpeechError.islandMessage` gibt ihn unverändert weiter.
public struct VoiceFailure: Error, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
}

/// Insel- und Reitertexte zu Endpunkt-Fehlern (Spracherkennung bzw. Vorlesen).
public enum VoiceTexts {
    public static func failure(_ error: any Error, kind: VoiceEndpointChange.Kind, host: String) -> String {
        let what = kind == .stt ? L("Spracherkennung") : L("Vorlesen")
        switch error as? VoiceEndpointError {
        case .invalidURL?: return L("%@: Adresse fehlt oder ist ungültig (nur http/https). Einstellungen → Stimme.", what)
        case .tooLarge?: return kind == .stt ? L("Aufnahme zu lang für die Spracherkennung (höchstens 5 Minuten).") : L("Vorlesen: Antwort von %@ zu groß.", host)
        case .timedOut?: return L("%@: %@ hat nicht rechtzeitig geantwortet.", what, host)
        case .unreachable?: return L("%@: %@ ist nicht erreichbar.", what, host)
        case .redirected(let status)?: return L("%@: %@ leitet um (HTTP %lld). Lotse folgt keiner Umleitung.", what, host, status)
        case .http(let status, let message)?:
            return message.isEmpty ? L("%@: %@ meldet HTTP %lld.", what, host, status) : L("%@: %@ meldet HTTP %lld: %@", what, host, status, message)
        case .badResponse?: return L("%@: unerwartete Antwort von %@.", what, host)
        case .keyUnreadable(let name)?: return L("%@: API-Schlüssel %@ im Schlüsselbund nicht lesbar.", what, name)
        case .insecureKey(let name)?:
            return L("%@: %@ ist per http (unverschlüsselt) eingetragen und nicht im eigenen Netz. Den API-Schlüssel %@ schickt Lotse dorthin nur über https: Adresse auf https ändern oder den Schlüssel löschen.", what, host, name)
        case nil: return L("%@ fehlgeschlagen: %@", what, error.localizedDescription)
        }
    }

    /// Hinweis im Reiter, sobald ein Endpunkt gewählt ist.
    public static func sttLeavesMac(_ host: String) -> String { L("Deine Aufnahme wird an %@ gesendet.", host) }
    public static func ttsLeavesMac(_ host: String) -> String { L("Der Antworttext wird an %@ gesendet.", host) }
}

/// Holt Status und höchstens `limit` Bytes einer Antwort auf der Delegate-Queue der Session und folgt keiner Umleitung (die kommt
/// als Antwort zurück). Mit `bytes(for:)` las der Aufrufer im kooperativen Pool: kam er nicht rechtzeitig dran, lief das Zeitlimit
/// der Session weiter, und eine längst eingetroffene Antwort endete als `.timedOut`.
private final class LimitedBody: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let limit: Int
    private let lock = NSLock()
    private var status = 0
    private var data = Data()
    private var done: CheckedContinuation<(Int, Data), Error>?

    private init(limit: Int) { self.limit = limit }

    static func fetch(_ request: URLRequest, session: URLSession, limit: Int) async throws -> (Int, Data) {
        let body = LimitedBody(limit: limit)
        let task = session.dataTask(with: request)
        task.delegate = body
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                body.lock.withLock { body.done = continuation }
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        lock.withLock { status = (response as? HTTPURLResponse)?.statusCode ?? 0 }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        let full = lock.withLock {
            data.append(chunk.prefix(limit - data.count))
            return data.count >= limit
        }
        guard full else { return }
        finish(nil)
        dataTask.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finish(error)
    }

    private func finish(_ error: Error?) {
        let (continuation, result) = lock.withLock { () -> (CheckedContinuation<(Int, Data), Error>?, (Int, Data)) in
            defer { done = nil }
            return (done, (status, data))
        }
        if let error { continuation?.resume(throwing: error) } else { continuation?.resume(returning: result) }
    }
}
