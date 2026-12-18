import Foundation
import os
import Testing
@testable import LotseCore

/// Spracherkennung und Vorlesen über Endpunkte (V2 Aufgabe 8). HTTP nur gegen einen Server auf 127.0.0.1 im Test.
@Suite struct WAVTests {
    @Test func headerAndLength() throws {
        let d = WAV.encode([0, 1, -1, Int16.max, Int16.min])
        #expect(d.count == 44 + 10)
        func u32(_ o: Int) -> UInt32 { d[o..<o + 4].enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * $1.offset) } }
        func u16(_ o: Int) -> UInt16 { UInt16(d[o]) | UInt16(d[o + 1]) << 8 }
        #expect(String(decoding: d[0..<4], as: UTF8.self) == "RIFF")
        #expect(u32(4) == 36 + 10)
        #expect(String(decoding: d[8..<16], as: UTF8.self) == "WAVEfmt ")
        #expect(u32(16) == 16 && u16(20) == 1 && u16(22) == 1)
        #expect(u32(24) == 16_000 && u32(28) == 32_000 && u16(32) == 2 && u16(34) == 16)
        #expect(String(decoding: d[36..<40], as: UTF8.self) == "data" && u32(40) == 10)
        #expect(Array(d[44..<48]) == [0, 0, 1, 0]) // little endian
        #expect(Array(d[50..<54]) == [0xFF, 0x7F, 0x00, 0x80])
    }

    @Test func floatSamplesAreClamped() {
        #expect(WAV.pcm16([0, 1, -1, 2, -3, .nan, 0.5]) == [0, 32767, -32767, 32767, -32767, 0, 16384])
        #expect(WAV.maxSamples(forBytes: 44 + 100) == 50)
    }
}

@Suite struct VoiceEndpointTests {
    @Test func localNetworkHosts() {
        for h in ["127.0.0.1", "127.1.2.3", "localhost", "::1", "[::1]", "10.0.0.5", "172.16.0.1", "172.31.255.255", "192.168.1.20",
                  "100.64.1.20", "100.127.255.1", "fd12:3456::1", "fc00::1", "whisper.local", "WHISPER.LOCAL.", "nas",
                  "127.1", "2130706433", "0x7f000001", "0x7F.1", "10.0.0", "167772161", "0xc0a80114", "nas-2", "0xmac"] {
            #expect(VoiceEndpoint.isLocalNetwork(host: h), "\(h)")
        }
        for h in ["", "8.8.8.8", "172.32.0.1", "172.15.0.1", "192.169.1.1", "100.128.0.1", "100.63.0.1", "11.0.0.1", "2001:db8::1",
                  "fe80::1", "api.openai.com", "local.example.com", "300.1.1.1",
                  // Zahlen ohne Punkt sind IPv4-Adressen, keine Namen: 134744072 = 0x08080808 = 8.8.8.8.
                  "134744072", "0x08080808", "8.526344", "0", "4294967296", "0x", "010.8.8.8", "0177.0.0.1", "1.2.3.4.5"] {
            #expect(!VoiceEndpoint.isLocalNetwork(host: h), "\(h)")
        }
    }

    @Test func onlyHTTPWithHostAndWithoutCredentials() {
        #expect(VoiceEndpoint.url("http://whisper.local:8080", path: VoiceEndpoint.transcriptionsPath)?.absoluteString
            == "http://whisper.local:8080/v1/audio/transcriptions")
        #expect(VoiceEndpoint.url(" https://example.com/v1/ ", path: VoiceEndpoint.speechPath)?.absoluteString
            == "https://example.com/v1/audio/speech") // kein doppeltes v1
        #expect(VoiceEndpoint.url("https://example.com/stt", path: VoiceEndpoint.transcriptionsPath)?.absoluteString
            == "https://example.com/stt/v1/audio/transcriptions")
        for bad in ["", "   ", "whisper.local:8080", "ftp://example.com", "file:///tmp/x", "http://", "http://u:p@example.com",
                    "http://u@example.com", "https://example.com/?k=1", "https://example.com/#x", "javascript:alert(1)"] {
            #expect(VoiceEndpoint.base(bad) == nil, "\(bad)")
        }
    }

    @Test func hostForNoticesAndLanguageCode() {
        #expect(VoiceEndpoint.host("http://Whisper.Local:8080/x") == "whisper.local:8080")
        #expect(VoiceEndpoint.host("https://example.com") == "example.com")
        #expect(VoiceEndpoint.host("") == "?")
        #expect(VoiceEndpoint.host("http://example.com:80") == "example.com")
        #expect(VoiceEndpoint.host("https://wеrkbuch.example") == "xn--wrkbuch-7gg.example")
        let long = "stt.example.com.files." + String(repeating: "cdn-eu-central-1-storage-x.", count: 4) + "evil.example"
        let shown = VoiceEndpoint.host("https://\(long)")
        #expect(shown.count == VoiceEndpoint.maxHostChars && shown.hasPrefix("…") && shown.hasSuffix("storage-x.evil.example"))
        #expect(VoiceEndpoint.languageCode("de-DE") == "de" && VoiceEndpoint.languageCode("en") == "en")
        #expect(VoiceEndpoint.languageCode("fr_FR") == "fr")
    }
}

@Suite struct VoiceClientTests {
    func stt(_ base: String, model: String = "whisper-1") -> VoiceSettings.STT { VoiceSettings.STT(engine: .openAICompatible, url: base, model: model) }
    func tts(_ base: String) -> VoiceSettings.TTS { VoiceSettings.TTS(engine: .openAICompatible, url: base, model: "kokoro", voice: "af_bella") }
    func client(key: String? = nil, timeout: TimeInterval = 5) -> VoiceClient { VoiceClient(timeout: timeout, key: { _ in key }) }
    func ok(_ json: String) -> LocalHTTPServer.Response { .init(headers: ["Content-Type": "application/json"], body: Data(json.utf8)) }

    @Test func multipartHasFieldsThenFile() {
        let body = Multipart.body(MultipartFile(field: "file", filename: "audio.wav", contentType: "audio/wav", data: Data("WAV".utf8)),
                                  fields: [("model", "whisper-1"), ("language", "de\r\nX: y")], boundary: "B")
        #expect(String(decoding: body, as: UTF8.self) == """
            --B\r\nContent-Disposition: form-data; name="model"\r\n\r\nwhisper-1\r\n\
            --B\r\nContent-Disposition: form-data; name="language"\r\n\r\nde X: y\r\n\
            --B\r\nContent-Disposition: form-data; name="file"; filename="audio.wav"\r\nContent-Type: audio/wav\r\n\r\nWAV\r\n--B--\r\n
            """)
    }

    @Test func multipartNamesCannotBreakTheHeader() {
        let file = MultipartFile(field: "f\"x", filename: "a\"\r\nX-Evil: 1", contentType: "audio/wav", data: Data())
        let head = String(decoding: Multipart.body(file, boundary: "B"), as: UTF8.self)
        #expect(head.contains(#"name="f%22x"; filename="a%22%0D%0AX-Evil: 1""#))
        #expect(!head.contains("\r\nX-Evil"))
    }

    @Test func transcriptionRequestCarriesKeyOnlyWhenSet() throws {
        let url = try #require(URL(string: "http://h/v1/audio/transcriptions"))
        let with = VoiceClient.transcriptionRequest(wav: Data(), url: url, model: "m", language: "de", key: "sk-1", boundary: "B", timeout: 30)
        #expect(with.httpMethod == "POST" && with.value(forHTTPHeaderField: "Authorization") == "Bearer sk-1")
        #expect(with.value(forHTTPHeaderField: "Content-Type") == "multipart/form-data; boundary=B")
        #expect(with.httpShouldHandleCookies == false && with.timeoutInterval == 30)
        let without = VoiceClient.transcriptionRequest(wav: Data(), url: url, model: "m", language: "", key: nil, boundary: "B", timeout: 30)
        #expect(without.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(!String(decoding: without.httpBody ?? Data(), as: UTF8.self).contains("name=\"language\""))
    }

    /// Eigene Wörter gehen als `prompt` mit; ohne sie kein Feld.
    @Test func transcriptionRequestCarriesPromptOnlyWhenSet() throws {
        let url = try #require(URL(string: "http://h/v1/audio/transcriptions"))
        let with = VoiceClient.transcriptionRequest(wav: Data(), url: url, model: "m", language: "de", prompt: "SHOP-59, Ada", key: nil,
                                                    boundary: "B", timeout: 30)
        #expect(String(decoding: with.httpBody ?? Data(), as: UTF8.self).contains("name=\"prompt\"\r\n\r\nSHOP-59, Ada\r\n"))
        let without = VoiceClient.transcriptionRequest(wav: Data(), url: url, model: "m", language: "de", key: nil, boundary: "B", timeout: 30)
        #expect(!String(decoding: without.httpBody ?? Data(), as: UTF8.self).contains("name=\"prompt\""))
    }

    @Test func parsesTextAndErrorBodies() throws {
        #expect(try VoiceClient.parseTranscription(status: 200, body: Data(#"{"text":" Hallo Welt. "}"#.utf8)) == "Hallo Welt.")
        func error(_ status: Int, _ body: String) -> VoiceEndpointError? {
            do { _ = try VoiceClient.parseTranscription(status: status, body: Data(body.utf8)); return nil } catch {
                return error as? VoiceEndpointError
            }
        }
        #expect(error(400, #"{"error":{"message":"model not found","type":"invalid_request_error"}}"#) == .http(status: 400, message: "model not found"))
        #expect(error(500, #"{"error":"boom"}"#) == .http(status: 500, message: "boom"))
        #expect(error(422, #"{"detail":"bad file"}"#) == .http(status: 422, message: "bad file"))
        #expect(error(503, "Service\nUnavailable") == .http(status: 503, message: "Service Unavailable"))
        #expect(error(401, String(repeating: "x", count: 500))?.message.count == 120)
        #expect(error(200, "<html>") == .badResponse)
        #expect(error(200, #"{"segments":[]}"#) == .badResponse)
        #expect(error(302, "") == .redirected(status: 302))
    }

    /// Echter Upload an einen lokalen Server: multipart mit Datei, Modell, Sprache, `response_format=json`, Schlüssel als Bearer.
    @Test func uploadsWAVWithFieldsAndKey() async throws {
        let server = try LocalHTTPServer(ok(#"{"text":"Mach ein Ticket"}"#))
        let names = NameLog()
        let c = VoiceClient(timeout: 5, key: { names.add($0); return "sk-test" })
        let text = try await c.transcribe(samples: [0, 0.5, -0.5, 0.2], overflowed: false, settings: stt(server.base, model: "large-v3"),
                                          language: "de-DE")
        #expect(text == "Mach ein Ticket")
        #expect(names.all == [VoiceClient.sttKeyName])
        let r = try #require(server.requests.first)
        #expect(r.method == "POST" && r.path == "/v1/audio/transcriptions")
        #expect(r.headers["authorization"] == "Bearer sk-test")
        #expect(r.headers["cookie"] == nil)
        let body = String(decoding: r.body, as: UTF8.self)
        #expect(body.contains("name=\"model\"\r\n\r\nlarge-v3\r\n"))
        #expect(body.contains("name=\"language\"\r\n\r\nde\r\n"))
        #expect(body.contains("name=\"response_format\"\r\n\r\njson\r\n"))
        #expect(body.contains("name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\nRIFF"))
        #expect(r.body.count > 44 + 8)
    }

    @Test func noKeyNoHeaderAndUnreadableKeyStops() async throws {
        let server = try LocalHTTPServer(ok(#"{"text":"ok"}"#))
        _ = try await client().transcribe(samples: [0.5], overflowed: false, settings: stt(server.base), language: "de")
        #expect(server.requests.first?.headers["authorization"] == nil)
        struct Locked: Error {}
        let locked = VoiceClient(timeout: 5, key: { _ in throw Locked() })
        await #expect(throws: VoiceEndpointError.keyUnreadable(VoiceClient.sttKeyName)) {
            try await locked.transcribe(samples: [0.5], overflowed: false, settings: stt(server.base), language: "de")
        }
        #expect(server.requests.count == 1)
    }

    @Test func ipv4Shorthand() {
        #expect(VoiceEndpoint.ipv4("127.1") == .address(0x7F00_0001))
        #expect(VoiceEndpoint.ipv4("10.1.258") == .address(0x0A01_0102))
        #expect(VoiceEndpoint.ipv4("0x7f000001") == .address(0x7F00_0001))
        #expect(VoiceEndpoint.ipv4("134744072") == .address(0x0808_0808))
        #expect(VoiceEndpoint.ipv4("whisper") == .name && VoiceEndpoint.ipv4("0xmac") == .name)
        #expect(VoiceEndpoint.ipv4("010.8.8.8") == .unclear && VoiceEndpoint.ipv4("256.1.1.1") == .unclear)
    }

    /// Schlüssel über http nur ins eigene Netz; nach draußen nur über https. Ohne Schlüssel geht http überall.
    @Test func keyOverPlainHTTPOnlyToLocalNetwork() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RecordingURLProtocol.self]
        let session = URLSession(configuration: config)
        let keyed = VoiceClient(timeout: 5, session: session, key: { _ in "sk-geheim" })
        let before = RecordingURLProtocol.hosts.count
        await #expect(throws: VoiceEndpointError.insecureKey(VoiceClient.sttKeyName)) {
            try await keyed.transcribe(samples: [0.5], overflowed: false, settings: stt("http://stt.example.com"), language: "de")
        }
        await #expect(throws: VoiceEndpointError.insecureKey(VoiceClient.ttsKeyName)) {
            try await keyed.speech(text: "Hallo", settings: tts("http://203.0.113.7:8880"))
        }
        await #expect(throws: VoiceEndpointError.insecureKey(VoiceClient.sttKeyName)) { // 8.8.8.8 als Zahl
            try await keyed.transcribe(samples: [0.5], overflowed: false, settings: stt("http://134744072:8080"), language: "de")
        }
        #expect(RecordingURLProtocol.hosts.count == before) // nichts gesendet
        #expect(try await keyed.transcribe(samples: [0.5], overflowed: false, settings: stt("https://stt.example.com"), language: "de") == "ok")
        #expect(try await keyed.transcribe(samples: [0.5], overflowed: false, settings: stt("http://192.168.1.20:8080"), language: "de") == "ok")
        let open = VoiceClient(timeout: 5, session: session, key: { _ in nil })
        #expect(try await open.transcribe(samples: [0.5], overflowed: false, settings: stt("http://stt.example.com"), language: "de") == "ok")
        #expect(VoiceTexts.failure(VoiceEndpointError.insecureKey("LOTSE_STT_KEY"), kind: .stt, host: "stt.example.com")
            == "Spracherkennung: stt.example.com ist per http (unverschlüsselt) eingetragen und nicht im eigenen Netz. Den API-Schlüssel "
            + "LOTSE_STT_KEY schickt Lotse dorthin nur über https: Adresse auf https ändern oder den Schlüssel löschen.")
    }

    /// Still nach Effektivwert je 100 ms: Rauschen und ein einzelnes Knacken gehen nicht hinaus, leise Sprache schon.
    @Test func silenceByRMS() {
        let second = WAV.sampleRate
        #expect(VoiceClient.isSilent([]))
        #expect(VoiceClient.isSilent((0..<second).map { Float($0 % 2 == 0 ? 0.004 : -0.004) }))
        var click = [Float](repeating: 0, count: second)
        click[800] = 0.3
        #expect(VoiceClient.isSilent(click))
        var speech = [Float](repeating: 0, count: second)
        for i in 4000..<6000 { speech[i] = 0.05 * sin(Float(i) * 0.2) }
        #expect(!VoiceClient.isSilent(speech))
    }

    @Test func silenceAndOverflowSendNothing() async throws {
        let server = try LocalHTTPServer(ok(#"{"text":"Untertitel im Auftrag des ZDF"}"#))
        #expect(try await client().transcribe(samples: [0, 0.001, -0.005], overflowed: false, settings: stt(server.base), language: "de") == "")
        #expect(try await client().transcribe(samples: [], overflowed: false, settings: stt(server.base), language: "de") == "")
        await #expect(throws: VoiceEndpointError.self) {
            try await client().transcribe(samples: [0.5], overflowed: true, settings: stt(server.base), language: "de")
        }
        await #expect(throws: VoiceEndpointError.tooLarge(bytes: VoiceClient.maxUploadBytes + 1, max: VoiceClient.maxUploadBytes)) {
            try await client().transcribe(wav: Data(count: VoiceClient.maxUploadBytes + 1), settings: stt(server.base), language: "de")
        }
        #expect(server.requests.isEmpty)
    }

    @Test func invalidAddressSendsNothing() async throws {
        await #expect(throws: VoiceEndpointError.invalidURL) {
            try await client().transcribe(samples: [0.5], overflowed: false, settings: stt("ftp://127.0.0.1:1"), language: "de")
        }
        await #expect(throws: VoiceEndpointError.invalidURL) {
            try await client().speech(text: "x", settings: tts(""))
        }
    }

    @Test func timeoutIsAnError() async throws {
        let server = try LocalHTTPServer(LocalHTTPServer.Response(body: Data(#"{"text":"spät"}"#.utf8), delay: .seconds(3)))
        // Ohne Zeitlimit käme nach 3 s eine gültige Antwort; der Fehler allein belegt das Limit.
        await #expect(throws: VoiceEndpointError.timedOut) {
            try await client(timeout: 0.5).transcribe(samples: [0.5], overflowed: false, settings: stt(server.base), language: "de")
        }
    }

    /// Eine Umleitung (auch auf denselben Host) wird nicht verfolgt: das Ziel bekommt nie eine Anfrage.
    @Test func redirectIsNotFollowed() async throws {
        let target = try LocalHTTPServer(ok(#"{"text":"umgeleitet"}"#))
        let server = try LocalHTTPServer(.init(status: 307, headers: ["Location": target.base + "/v1/audio/transcriptions"]))
        await #expect(throws: VoiceEndpointError.redirected(status: 307)) {
            try await client(key: "sk").transcribe(samples: [0.5], overflowed: false, settings: stt(server.base), language: "de")
        }
        #expect(server.requests.count == 1 && target.requests.isEmpty)
    }

    /// Ein gesetztes Cookie kommt bei der nächsten Anfrage nicht mit.
    @Test func cookiesAreNeitherStoredNorSent() async throws {
        let server = try LocalHTTPServer(.init(headers: ["Set-Cookie": "sid=geheim; Path=/", "Content-Type": "application/json"],
                                               body: Data(#"{"text":"a"}"#.utf8)))
        let c = client()
        _ = try await c.transcribe(samples: [0.5], overflowed: false, settings: stt(server.base), language: "de")
        _ = try await c.transcribe(samples: [0.5], overflowed: false, settings: stt(server.base), language: "de")
        #expect(server.requests.count == 2 && server.requests.allSatisfy { $0.headers["cookie"] == nil })
    }

    @Test func unreachableHost() async throws {
        let server = try LocalHTTPServer(ok("{}"))
        let base = server.base
        _ = consume server // Port frei, niemand hört mehr zu
        await #expect(throws: VoiceEndpointError.self) {
            try await client(timeout: 2).transcribe(samples: [0.5], overflowed: false, settings: stt(base), language: "de")
        }
    }

    @Test func speechPostsJSONAndReturnsAudio() async throws {
        let wav = WAV.encode([1, 2, 3])
        let server = try LocalHTTPServer(.init(headers: ["Content-Type": "audio/wav"], body: wav))
        let audio = try await client(key: "tk").speech(text: String(repeating: "a", count: 5000), settings: tts(server.base + "/v1"))
        #expect(audio == wav)
        let r = try #require(server.requests.first)
        #expect(r.path == "/v1/audio/speech" && r.headers["authorization"] == "Bearer tk")
        #expect(r.headers["content-type"] == "application/json")
        let body = try JSONValue.parse(r.body)
        #expect(body["model"]?.stringValue == "kokoro" && body["voice"]?.stringValue == "af_bella")
        #expect(body["response_format"]?.stringValue == "wav")
        #expect(body["input"]?.stringValue?.count == VoiceClient.maxSpeechCharacters)
    }

    @Test func speechErrorsAndEmptyAudio() async throws {
        let failing = try LocalHTTPServer(.init(status: 404, body: Data(#"{"error":{"message":"voice not found"}}"#.utf8)))
        await #expect(throws: VoiceEndpointError.http(status: 404, message: "voice not found")) {
            try await client().speech(text: "Hallo", settings: tts(failing.base))
        }
        let empty = try LocalHTTPServer(.init())
        await #expect(throws: VoiceEndpointError.badResponse) { try await client().speech(text: "Hallo", settings: tts(empty.base)) }
    }

    @Test func messagesNameHostAndStatusButNoKey() {
        let host = "whisper.local:8080"
        #expect(VoiceTexts.failure(VoiceEndpointError.http(status: 401, message: "invalid api key"), kind: .stt, host: host)
            == "Spracherkennung: whisper.local:8080 meldet HTTP 401: invalid api key")
        #expect(VoiceTexts.failure(VoiceEndpointError.timedOut, kind: .tts, host: host) == "Vorlesen: whisper.local:8080 hat nicht rechtzeitig geantwortet.")
        #expect(VoiceTexts.failure(VoiceEndpointError.redirected(status: 302), kind: .stt, host: host)
            == "Spracherkennung: whisper.local:8080 leitet um (HTTP 302). Lotse folgt keiner Umleitung.")
        #expect(VoiceTexts.failure(VoiceEndpointError.invalidURL, kind: .stt, host: "?")
            == "Spracherkennung: Adresse fehlt oder ist ungültig (nur http/https). Einstellungen → Stimme.")
        #expect(SpeechError.islandMessage(for: VoiceFailure("Text"), microphoneGranted: true) == "Text")
        #expect(VoiceEndpointError.http(status: 500, message: "geheim").traceStatus == "http 500")
    }
}

private extension VoiceEndpointError {
    var message: String { if case .http(_, let m) = self { m } else { "" } }
}

private final class NameLog: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String] = []
    func add(_ n: String) { lock.withLock { names.append(n) } }
    var all: [String] { lock.withLock { names } }
}

@Suite struct VoiceSettingsTests {
    func dec(_ s: String) throws -> Settings { try Settings.decode(Data(s.utf8)) }

    /// Alte settings.json ohne `voice`: Vorlesen an → Apple, sonst aus; Spracherkennung Apple.
    @Test func oldFileWithoutVoiceMigrates() throws {
        #expect(try dec(#"{"speakAnswers":true}"#).voice == VoiceSettings(tts: VoiceSettings.TTS(engine: .apple)))
        #expect(try dec(#"{"speakAnswers":false}"#).voice == VoiceSettings())
        #expect(try dec("{}").voice.stt.engine == .apple)
        // Steht `voice` schon da, gilt es; das alte Feld zählt nicht mehr und wird nicht zurückgeschrieben.
        let s = try dec(#"{"speakAnswers":true,"voice":{"tts":{"engine":"off"}}}"#)
        #expect(s.voice.tts.engine == .off)
        let obj = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
        #expect(obj["speakAnswers"] == nil && obj["voice"] != nil)
    }

    /// Alte settings.json mit `voice.stt.interim` (Zwischentext beim Endpunkt, entfernt): lädt ohne Fehler, das Feld wird
    /// übergangen und nicht zurückgeschrieben.
    @Test func oldInterimFieldIsIgnored() throws {
        let s = try dec(#"{"voice":{"stt":{"engine":"openai-compatible","url":"http://10.0.0.2:8080","model":"large-v3","interim":true}}}"#)
        #expect(s.voice.stt == VoiceSettings.STT(engine: .openAICompatible, url: "http://10.0.0.2:8080", model: "large-v3"))
        #expect(try dec(#"{"voice":{"stt":{"interim":false}}}"#).voice.stt == VoiceSettings.STT())
        let voice = try #require((try JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])?["voice"] as? [String: Any])
        #expect((voice["stt"] as? [String: Any])?["interim"] == nil)
    }

    @Test func roundTripAndDefaults() throws {
        var s = Settings()
        s.voice.stt = VoiceSettings.STT(engine: .openAICompatible, url: "http://whisper.local:8080", model: "large-v3")
        s.voice.tts = VoiceSettings.TTS(engine: .apple, appleVoices: ["de": "com.apple.voice.Anna"])
        let data = try JSONEncoder().encode(s)
        let voice = try #require((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["voice"] as? [String: Any])
        #expect((voice["stt"] as? [String: Any])?["engine"] as? String == "openai-compatible")
        #expect(try Settings.decode(data) == s)
        // Teilangaben: der Rest bleibt Standard.
        let partial = try dec(#"{"voice":{"stt":{"engine":"openai-compatible","url":"http://h:1"}}}"#)
        #expect(partial.voice.stt.model == "whisper-1" && partial.voice.tts == VoiceSettings.TTS())
        #expect(throws: SettingsError.self) { try dec(#"{"voice":{"stt":{"engine":"cloud"}}}"#) }
        #expect(s.voice.tts.appleVoice(for: "de-DE") == "com.apple.voice.Anna" && s.voice.tts.appleVoice(for: "en-US") == nil)
    }

    /// Sprechtempo: alte Dateien ohne `rate` lesen 1, Werte außerhalb 0,8…2 werden begrenzt (Laden, Setzen, init).
    @Test func rateDefaultsAndIsClamped() throws {
        #expect(try dec(#"{"voice":{"tts":{"engine":"apple"}}}"#).voice.tts.rate == 1)
        #expect(try dec(#"{"voice":{"tts":{"rate":1.8}}}"#).voice.tts.rate == 1.8)
        #expect(try dec(#"{"voice":{"tts":{"rate":3}}}"#).voice.tts.rate == 2)
        #expect(try dec(#"{"voice":{"tts":{"rate":0.1}}}"#).voice.tts.rate == 0.8)
        var tts = VoiceSettings.TTS(rate: 5)
        #expect(tts.rate == 2)
        tts.rate = 0
        #expect(tts.rate == 0.8)
        tts.rate = .nan
        #expect(tts.rate == 1)
        tts.rate = 1.25
        let data = try JSONEncoder().encode(tts)
        #expect((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["rate"] as? Double == 1.25)
        #expect(try JSONDecoder().decode(VoiceSettings.TTS.self, from: data) == tts)
    }
}

/// Ein von außen gesetzter Endpunkt ist eine Lockerung: bis „Übernehmen“ gilt der bestätigte Wert (bzw. Apple/aus).
@Suite struct VoiceRelaxationTests {
    func endpoint(_ url: String = "http://whisper.local:8080", model: String = "whisper-1") -> Settings {
        var s = Settings()
        s.voice.stt = VoiceSettings.STT(engine: .openAICompatible, url: url, model: model)
        return s
    }

    @Test func externalSTTEndpointWaits() throws {
        let rules = ApprovalRules(Settings())
        let pending = try #require(rules.applyExternal(endpoint()))
        #expect(rules.effective.voice.stt.engine == .apple)
        #expect(pending.strict.voice.stt.engine == .apple) // wird so zurückgeschrieben
        #expect(pending.voiceEndpoints == [VoiceEndpointChange(kind: .stt, host: "whisper.local:8080", plainHTTP: true, localNetwork: true)])
        #expect(pending.question
            == "settings.json wurde von außen geändert: Spracherkennung schickt Aufnahmen unverschlüsselt an „whisper.local:8080“. Übernehmen?")
        #expect(pending.detail(hasKey: { _ in false })
            == "+ Spracherkennung über „whisper.local:8080“ (http, unverschlüsselt, ohne API-Schlüssel; Aufnahmen verlassen den Mac)")
        #expect(pending.detail(hasKey: { _ in true })
            == "+ Spracherkennung über „whisper.local:8080“ (http, unverschlüsselt, mit API-Schlüssel LOTSE_STT_KEY; Aufnahmen verlassen den Mac)")
        let confirmed = try #require(rules.confirm(pending, onto: pending.strict))
        #expect(confirmed.voice.stt == endpoint().voice.stt && rules.effective.voice.stt == endpoint().voice.stt)
        #expect(rules.pending == nil)
    }

    @Test func rejectKeepsApple() throws {
        let rules = ApprovalRules(Settings())
        _ = try #require(rules.applyExternal(endpoint()))
        rules.reject()
        #expect(rules.effective.voice.stt.engine == .apple && rules.pending == nil)
    }

    @Test func changedHostWaitsWithOldEndpoint() throws {
        let rules = ApprovalRules(endpoint())
        let pending = try #require(rules.applyExternal(endpoint("http://evil.example:9000")))
        #expect(rules.effective.voice.stt.url == "http://whisper.local:8080")
        #expect(pending.voiceEndpoints.map(\.host) == ["evil.example:9000"])
        #expect(pending.detail(hasKey: { $0 == .stt }).contains("API-Schlüssel LOTSE_STT_KEY geht über http nicht hinaus"))
    }

    @Test func modelChangeAndSwitchingBackApplyAtOnce() {
        let rules = ApprovalRules(endpoint())
        #expect(rules.applyExternal(endpoint(model: "large-v3")) == nil)
        #expect(rules.effective.voice.stt.model == "large-v3")
        #expect(rules.applyExternal(endpoint("http://whisper.local:8080/")) == nil) // gleicher Endpunkt
        #expect(rules.applyExternal(Settings()) == nil)
        #expect(rules.effective.voice.stt.engine == .apple)
    }

    @Test func externalTTSEndpointWaitsButAppleSpeechDoesNot() throws {
        let rules = ApprovalRules(Settings())
        var apple = Settings()
        apple.voice.tts.engine = .apple
        #expect(rules.applyExternal(apple) == nil && rules.effective.voice.tts.engine == .apple)
        var remote = apple
        remote.voice.tts = VoiceSettings.TTS(engine: .openAICompatible, url: "https://tts.example.com", voice: "af_bella")
        let pending = try #require(rules.applyExternal(remote))
        #expect(rules.effective.voice.tts.engine == .apple)
        #expect(pending.question == "settings.json wurde von außen geändert: Vorlesen schickt Antworttexte an „tts.example.com“. Übernehmen?")
    }

    @Test func togetherWithLevelInOneQuestion() throws {
        let rules = ApprovalRules(Settings())
        var s = endpoint()
        s.approvals.level = .bypass
        let pending = try #require(rules.applyExternal(s))
        #expect(pending.question == "settings.json wurde von außen geändert: Modus „Bypass“ lockert die Rückfragen, dazu Spracherkennung schickt Aufnahmen unverschlüsselt an „whisper.local:8080“. Übernehmen?")
    }

    /// Sprechtempo lockert nichts: von außen geändert gilt es sofort, auch wenn gleichzeitig ein neuer Endpunkt wartet.
    @Test func rateAppliesAtOnce() throws {
        var remote = Settings()
        remote.voice.tts = VoiceSettings.TTS(engine: .openAICompatible, url: "http://kokoro.local:8880")
        let rules = ApprovalRules(remote)
        var faster = remote
        faster.voice.tts.rate = 1.8
        #expect(rules.applyExternal(faster) == nil && rules.pending == nil)
        #expect(rules.effective.voice.tts.rate == 1.8)
        // Neuer Endpunkt und neues Tempo: der Endpunkt wartet, das Tempo gilt.
        var moved = faster
        moved.voice.tts.url = "http://other.local:8880"
        moved.voice.tts.rate = 1.5
        let pending = try #require(rules.applyExternal(moved))
        #expect(rules.effective.voice.tts.url == "http://kokoro.local:8880" && rules.effective.voice.tts.rate == 1.5)
        #expect(pending.strict.voice.tts.rate == 1.5)
        let confirmed = try #require(rules.confirm(pending, onto: pending.strict))
        #expect(confirmed.voice.tts.url == "http://other.local:8880" && confirmed.voice.tts.rate == 1.5)
    }

    /// Reiter: gezeigt wird der wirksame Stand, gespeichert nie die unbestätigte Lockerung von der Platte.
    @Test func tabShowsAndSavesOnlyConfirmed() throws {
        let rules = ApprovalRules(Settings())
        _ = try #require(rules.applyExternal(endpoint()))
        #expect(rules.overlay(endpoint()).voice.stt.engine == .apple)
        #expect(rules.mergedForSave(endpoint()).voice.stt.engine == .apple)
        // Im Reiter selbst gesetzt: gilt sofort, die offene Frage entfällt.
        rules.apply(endpoint())
        #expect(rules.effective.voice.stt.engine == .openAICompatible && rules.pending == nil)
    }
}

@Suite struct ReadAloudTests {
    /// Sprechtaste während der Endpunkt noch rechnet: das später ankommende Audio wird nicht gespielt.
    @Test func interruptDropsLateAudio() {
        var m = ReadAloudMachine()
        let id = m.begin()
        #expect(m.isActive)
        m.interrupt()
        let played = m.audioReady(id)
        #expect(!played && m.state == .idle)
    }

    @Test func newerRequestWins() {
        var m = ReadAloudMachine()
        let first = m.begin()
        let second = m.begin()
        let old = m.audioReady(first)
        #expect(!old)
        m.finished(first) // spät gemeldetes Ende des alten ändert nichts
        #expect(m.state == .fetching(second))
        let current = m.audioReady(second)
        #expect(current && m.state == .playing(second))
        m.finished(second)
        #expect(m.state == .idle)
    }

    /// Endpunkt Satz für Satz: weitere Teile desselben Auftrags spielen, ein abgebrochener nicht.
    @Test func laterPartsOfTheSameRequestPlay() {
        var m = ReadAloudMachine()
        let id = m.begin()
        #expect(m.audioReady(id) && m.audioReady(id) && m.runs(id))
        m.interrupt()
        #expect(!m.audioReady(id) && !m.runs(id))
    }

    @Test func plainTextHasNoMarkdown() {
        #expect(SpeechText.plain("**Erledigt:** Ticket `SHOP-41` ist _angelegt_.") == "Erledigt: Ticket SHOP-41 ist angelegt.")
        #expect(SpeechText.plain("## Termine\n- 10:00 Abstimmung\n- 16:15 *Zahnarzt*\n1. eins") == "Termine\n10:00 Abstimmung\n16:15 Zahnarzt\neins")
        #expect(SpeechText.plain("Siehe [das Ticket](https://example.com/t/1).") == "Siehe das Ticket.")
        #expect(SpeechText.plain("```\nlet x = 1\n```\nFertig.") == "let x = 1\nFertig.")
        #expect(SpeechText.plain("| A | B |\n|---|---|\n| 1 | 2 |") == "A, B\n1, 2")
        #expect(SpeechText.plain("snake_case_name und 3 * 4 = 12") == "snake_case_name und 3 * 4 = 12")
        #expect(SpeechText.plain("> Zitat\n---\nEnde") == "Zitat\nEnde")
    }
}

/// Sätze nach der Antwortsprache, kurze Stücke zusammengelegt.
@Suite struct SpeechPartsTests {
    @Test func sentencesWithNumbersAndAbbreviations() {
        #expect(SpeechParts.split("Es ist 9.30 Uhr und das Treffen beginnt gleich. Danach z. B. mit Dr. Müller über das Budget sprechen.",
                                  language: "de-DE")
            == ["Es ist 9.30 Uhr und das Treffen beginnt gleich.", "Danach z. B. mit Dr. Müller über das Budget sprechen."])
        #expect(SpeechParts.split("Mr. Smith arrives at 3 p.m. today with the report. He brings e.g. the U.S. numbers for the review.",
                                  language: "en-US")
            == ["Mr. Smith arrives at 3 p.m. today with the report.", "He brings e.g. the U.S. numbers for the review."])
        #expect(SpeechParts.split("Version 1.2.3 ist seit dem 17.12.2026 verfügbar. Das Update läuft automatisch durch.", language: "de-DE")
            == ["Version 1.2.3 ist seit dem 17.12.2026 verfügbar.", "Das Update läuft automatisch durch."])
    }

    /// Kurze Stücke hängen am nächsten Satz, ein kurzes Ende am vorigen; Zeilen trennen, ihr Umbruch bleibt im Teil.
    @Test func shortPiecesAreMerged() {
        #expect(SpeechParts.split("Erledigt. Ich habe das Ticket SHOP-41 für dich angelegt.", language: "de-DE")
            == ["Erledigt. Ich habe das Ticket SHOP-41 für dich angelegt."])
        #expect(SpeechParts.split("Das Ticket SHOP-41 ist jetzt angelegt. Sonst noch was?", language: "de-DE")
            == ["Das Ticket SHOP-41 ist jetzt angelegt. Sonst noch was?"])
        #expect(SpeechParts.split("Termine\n10:00 Abstimmung mit dem ganzen Team\n16:15 Zahnarzt in der Innenstadt", language: "de-DE")
            == ["Termine\n10:00 Abstimmung mit dem ganzen Team", "16:15 Zahnarzt in der Innenstadt"])
        #expect(SpeechParts.split("Ja.", language: "de-DE") == ["Ja."])
        #expect(SpeechParts.split(" \n ", language: "de-DE").isEmpty && SpeechParts.split("", language: "de-DE").isEmpty)
    }
}

/// Abruf zum Einsetzen: jeder Teil wartet, bis der Test ihn freigibt (Audio „<Text>!“) oder scheitern lässt; merkt sich Beginn,
/// Abbruch und wie viele Anfragen gleichzeitig liefen.
private final class FakeFetcher: Sendable {
    private struct State {
        var started: [String] = []
        var cancelled: [String] = []
        var results: [String: Result<String, VoiceEndpointError>] = [:]
        var inFlight = 0
        var maxInFlight = 0
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    var started: [String] { state.withLock { $0.started } }
    var cancelled: [String] { state.withLock { $0.cancelled } }
    var maxInFlight: Int { state.withLock { $0.maxInFlight } }

    func release(_ text: String, _ result: Result<String, VoiceEndpointError>? = nil) {
        state.withLock { $0.results[text] = result ?? .success(text + "!") }
    }

    func fetch(_ text: String) async throws -> String {
        state.withLock { $0.started.append(text); $0.inFlight += 1; $0.maxInFlight = max($0.maxInFlight, $0.inFlight) }
        defer { state.withLock { $0.inFlight -= 1 } }
        while true {
            if let r = state.withLock({ $0.results[text] }) { return try r.get() }
            do { try await Task.sleep(for: .milliseconds(2)) } catch {
                state.withLock { $0.cancelled.append(text) }
                throw error
            }
        }
    }

    func waitUntilStarted(_ n: Int) async throws {
        while started.count < n { try await Task.sleep(for: .milliseconds(2)) }
    }
}

/// Wiedergabe zum Einsetzen: merkt sich, was spielt; ein Teil endet erst, wenn der Test ihn freigibt (`hold`).
private final class FakePlayer: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (played: [String](), held: Set<Int>()))
    init(hold: Set<Int> = []) { state.withLock { $0.held = hold } }

    var played: [String] { state.withLock { $0.played } }
    func finish(_ i: Int) { state.withLock { _ = $0.held.remove(i) } }

    func play(_ i: Int, _ audio: String) async throws {
        state.withLock { $0.played.append(audio) }
        while state.withLock({ $0.held.contains(i) }) { try await Task.sleep(for: .milliseconds(2)) }
    }
}

@Suite struct ReadAloudPipelineTests {
    let parts = ["a", "b", "c", "d", "e"]

    /// Reihenfolge bleibt, auch wenn spätere Teile zuerst fertig wären; immer nur eine Anfrage zur Zeit.
    @Test func orderIsKeptAndRequestsRunOneAtATime() async throws {
        let fetcher = FakeFetcher(), player = FakePlayer()
        for p in parts.reversed() { fetcher.release(p) }
        try await ReadAloudPipeline.run(parts, fetch: fetcher.fetch, play: player.play)
        #expect(player.played == ["a!", "b!", "c!", "d!", "e!"])
        #expect(fetcher.started == parts && fetcher.maxInFlight == 1)
    }

    /// Während Teil 0 spielt, werden höchstens `ahead` (2) weitere geholt; endet er, kommt der nächste dran.
    @Test func prefetchDepth() async throws {
        let fetcher = FakeFetcher(), player = FakePlayer(hold: [0, 1])
        for p in parts { fetcher.release(p) }
        let run = Task { try await ReadAloudPipeline.run(parts, fetch: fetcher.fetch, play: player.play) }
        try await fetcher.waitUntilStarted(3)
        try await Task.sleep(for: .milliseconds(50))
        #expect(player.played == ["a!"] && fetcher.started == ["a", "b", "c"])
        player.finish(0)
        try await fetcher.waitUntilStarted(4)
        while player.played.count < 2 { try await Task.sleep(for: .milliseconds(2)) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(player.played == ["a!", "b!"] && fetcher.started == ["a", "b", "c", "d"])
        player.finish(1)
        try await run.value
        #expect(player.played == ["a!", "b!", "c!", "d!", "e!"])
    }

    /// Abbruch (Sprechtaste/Esc): die laufende Anfrage endet, spätere werden nie gestellt, nichts spielt mehr.
    @Test func cancelStopsFurtherRequests() async throws {
        let fetcher = FakeFetcher(), player = FakePlayer()
        fetcher.release("a")
        let run = Task { try await ReadAloudPipeline.run(parts, fetch: fetcher.fetch, play: player.play) }
        try await fetcher.waitUntilStarted(2) // b hängt
        while player.played.isEmpty { try await Task.sleep(for: .milliseconds(2)) } // a spielt
        run.cancel()
        await #expect(throws: CancellationError.self) { try await run.value }
        fetcher.release("b")
        try await Task.sleep(for: .milliseconds(50))
        #expect(fetcher.started == ["a", "b"])
        #expect(fetcher.cancelled == ["b"])
        #expect(player.played == ["a!"])
    }

    /// Scheitert ein späterer Teil, spielen die davor, dann endet es mit dem Fehler; danach wird nichts mehr angefragt.
    @Test func failureMidway() async throws {
        let fetcher = FakeFetcher(), player = FakePlayer()
        fetcher.release("a"); fetcher.release("b"); fetcher.release("d"); fetcher.release("e")
        fetcher.release("c", .failure(.http(status: 500, message: "boom")))
        await #expect(throws: VoiceEndpointError.http(status: 500, message: "boom")) {
            try await ReadAloudPipeline.run(parts, fetch: fetcher.fetch, play: player.play)
        }
        try await Task.sleep(for: .milliseconds(30))
        #expect(player.played == ["a!", "b!"] && fetcher.started == ["a", "b", "c"])
    }
}

@Test func traceVoiceLineHasNoText() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-trace-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let log = TraceLog(directory: dir, enabled: true)
    await log.voice("stt", engine: "openai-compatible", host: "whisper.local:8080", ms: 812, status: "ok")
    await log.voice("tts", engine: "apple", host: nil, ms: 3, status: "ok")
    let file = try #require(FileManager.default.contentsOfDirectory(atPath: dir.path).first)
    let lines = try String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8).split(separator: "\n")
        .map { try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
    #expect(lines.count == 2)
    #expect(lines[0]["kind"] as? String == "stt" && lines[0]["host"] as? String == "whisper.local:8080")
    #expect(lines[0]["ms"] as? Int == 812 && lines[0]["status"] as? String == "ok" && lines[0]["engine"] as? String == "openai-compatible")
    #expect(Set(lines[0].keys) == ["t", "seq", "kind", "engine", "host", "ms", "status"] || Set(lines[0].keys) == ["t", "kind", "engine", "host", "ms", "status"])
    #expect(lines[1]["kind"] as? String == "tts" && lines[1]["host"] == nil)
}

/// Fängt Anfragen ab (nie echtes Netz): merkt sich den Host und antwortet `{"text":"ok"}` bzw. WAV.
final class RecordingURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var hosts: [String] = []
    private static let lock = NSLock()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.withLock { Self.hosts.append(request.url?.host() ?? "") }
        let url = request.url ?? URL(fileURLWithPath: "/")
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"text":"ok"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
