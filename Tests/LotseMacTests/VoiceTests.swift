import AVFoundation
import Foundation
import LotseCore
import Testing
@testable import LotseMac

/// Spracherkennung zum Einsetzen: liefert Text oder wirft; zählt Aufrufe.
@MainActor final class FakeTranscriber: Transcribing {
    var result: Result<String, Error> = .success("Hallo")
    var starts: [Locale] = []
    /// Eigene Wörter je Start.
    var terms: [[String]] = []
    /// Zwischentext im Strom.
    var partial = ""
    var finishes = 0
    var cancels = 0
    init(_ result: Result<String, Error> = .success("Hallo")) { self.result = result }
    func start(locale: Locale) async throws -> AsyncStream<TranscriptUpdate> {
        starts.append(locale)
        let partial = partial
        return AsyncStream { $0.yield(TranscriptUpdate(text: partial, level: 0.2)); $0.finish() }
    }
    func start(locale: Locale, terms: [String]) async throws -> AsyncStream<TranscriptUpdate> {
        self.terms.append(terms)
        return try await start(locale: locale)
    }
    func finish() async throws -> String { finishes += 1; return try result.get() }
    func cancel() async { cancels += 1 }
}

/// Endpunkt zum Einsetzen: `stop()` gibt das Mikrofon gleich frei, die Erkennung wartet auf `release` (Server rechnet).
@MainActor final class PendingTranscriber: Transcribing {
    let gate = Gate()
    var starts = 0
    var stops = 0
    func start(locale: Locale) async throws -> AsyncStream<TranscriptUpdate> {
        starts += 1
        return AsyncStream { $0.finish() }
    }
    func finish() async throws -> String { try await stop().text() }
    func stop() async throws -> Recognition {
        stops += 1
        let gate = gate
        return .pending { try await gate.wait() }
    }
    func cancel() async {}
}

/// Hält bis `open(text)`; abbrechbar (wie ein Upload, der beim Abbruch des Tasks endet).
actor Gate {
    private var text: String?
    func open(_ t: String) { text = t }
    func wait() async throws -> String {
        while text == nil {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(5))
        }
        return text ?? ""
    }
}

final class FakeSpeaker: Speaking {
    var spoken: [(String, String)] = []
    var stops = 0
    var error: Error?
    /// Die Wiedergabe beginnt erst nach dieser Zeit (z. B. Abruf des ersten Satzes).
    var startAfter: Duration = .zero
    /// Wirft `error` erst nach dem Beginn der Wiedergabe (ein späterer Satz scheitert).
    var failAfterStart = false
    /// Läuft, kurz bevor `error` geworfen wird (z. B. Sprechtaste gerade gedrückt).
    var beforeFailing: (() -> Void)?
    var isSpeaking: Bool { !spoken.isEmpty && stops == 0 }
    func speak(_ text: String, language: String, started: @escaping @MainActor () -> Void) async throws {
        spoken.append((text, language))
        if let error, !failAfterStart { throw error }
        if startAfter > .zero { try await Task.sleep(for: startAfter) }
        started()
        try await Task.sleep(for: .milliseconds(30)) // spielt
        if let error {
            beforeFailing?()
            throw error
        }
    }
    func stop() { stops += 1 }
}

func traceLines(_ dir: URL) throws -> [[String: Any]] {
    let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
    return try files.sorted().flatMap { f in
        try String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8).split(separator: "\n")
            .map { try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
    }
}

@Suite struct VoiceInputTests {
    let endpoint = VoiceSettings.STT(engine: .openAICompatible, url: "http://whisper.local:8080", model: "m")

    @Test func picksEngineFromConfigAtEachStart() async throws {
        let apple = FakeTranscriber(.success("apfel"))
        let remote = FakeTranscriber(.success("server"))
        var config = VoiceSettings.STT()
        var made: [VoiceSettings.STT] = []
        let input = VoiceInput(apple: apple, config: { config }, makeEndpoint: { made.append($0); return remote })
        _ = try await input.start(locale: Locale(identifier: "de-DE"))
        #expect(try await input.finish() == "apfel")
        config = endpoint
        _ = try await input.start(locale: Locale(identifier: "de-DE"))
        config = VoiceSettings.STT() // während der Aufnahme umgestellt: finish geht an die gestartete Engine
        #expect(try await input.finish() == "server")
        #expect(made == [endpoint] && apple.finishes == 1 && remote.finishes == 1)
        #expect(try await input.finish() == "") // nichts mehr offen
    }

    /// Fehler des Endpunkts: Inseltext mit Host und Status, Zeile `stt` ohne Text; nichts geht an das Modell (der Aufrufer bekommt
    /// keinen Text).
    @Test func endpointErrorBecomesIslandTextAndTraceLine() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-voice-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let remote = FakeTranscriber(.failure(VoiceEndpointError.http(status: 401, message: "invalid api key")))
        let input = VoiceInput(apple: FakeTranscriber(), config: { endpoint }, makeEndpoint: { _ in remote })
        input.trace = TraceLog(directory: dir, enabled: true)
        _ = try await input.start(locale: Locale(identifier: "de-DE"))
        await #expect(throws: VoiceFailure("Spracherkennung: whisper.local:8080 meldet HTTP 401: invalid api key")) {
            try await input.finish()
        }
        let line = try #require(try traceLines(dir).first)
        #expect(line["kind"] as? String == "stt" && line["engine"] as? String == "openai-compatible")
        #expect(line["host"] as? String == "whisper.local:8080" && line["status"] as? String == "http 401" && line["ms"] is Int)
        #expect(line["text"] == nil)
    }

    /// Eigene Wörter: Begriffe an die Engine, Ersetzungen auf Zwischen- und Endtext (auch nach dem Upload eines Endpunkts); es gilt
    /// die Liste vom Start der Aufnahme.
    @Test func wordsGoToTheEngineAndReplaceText() async throws {
        let apple = FakeTranscriber(.success("Ticketshop 59 für A anlegen"))
        apple.partial = "ticketshop 59"
        var words = WordList("SHOP-59\nTicketshop 59 → SHOP-59\nA → Ada")
        let input = VoiceInput(apple: apple, config: { VoiceSettings.STT() }, makeEndpoint: { _ in FakeTranscriber() }, words: { words })
        let updates = try await input.start(locale: Locale(identifier: "de-DE"))
        words = WordList()
        var partials: [String] = []
        for await u in updates { partials.append(u.text) }
        #expect(apple.terms == [["SHOP-59", "Ada"]] && partials == ["SHOP-59"])
        #expect(try await input.finish() == "SHOP-59 für Ada anlegen")
        // Endpunkt: der Upload läuft erst nach stop(), die Ersetzung danach.
        let remote = PendingTranscriber()
        words = WordList("A → Ada")
        let viaServer = VoiceInput(apple: apple, config: { endpoint }, makeEndpoint: { _ in remote }, words: { words })
        _ = try await viaServer.start(locale: Locale(identifier: "de-DE"))
        guard case .pending(let work) = try await viaServer.stop() else { Issue.record("kein Upload"); return }
        await remote.gate.open("Frag A")
        #expect(try await work() == "Frag Ada")
        // Ohne Wörter bleibt alles, wie es ist.
        words = WordList()
        _ = try await input.start(locale: Locale(identifier: "de-DE"))
        let plain = try await input.finish()
        #expect(apple.terms.last == [] && plain == "Ticketshop 59 für A anlegen")
    }

    /// Zwischentext: Ersetzungen auf festen und vorläufigen Teil, das Leerzeichen dazwischen bleibt.
    @Test func replacementsApplyToBothPartsOfLiveText() {
        let words = WordList("A → Ada\nTicketshop 59 → SHOP-59")
        let u = VoiceInput.replaced(TranscriptUpdate(stable: "Frag A", volatile: " zu Ticketshop 59", level: 0.3), words)
        #expect(u.stable == "Frag Ada" && u.volatile == " zu SHOP-59" && u.level == 0.3)
        #expect(u.text == "Frag Ada zu SHOP-59")
    }

    @Test func appleLineHasNoHostAndCancelReachesEngine() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-voice-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let apple = FakeTranscriber(.success("Wie spät ist es"))
        let input = VoiceInput(apple: apple, config: { VoiceSettings.STT() }, makeEndpoint: { _ in FakeTranscriber() })
        input.trace = TraceLog(directory: dir, enabled: true)
        _ = try await input.start(locale: Locale(identifier: "de-DE"))
        _ = try await input.finish()
        _ = try await input.start(locale: Locale(identifier: "de-DE"))
        await input.cancel()
        #expect(apple.cancels == 1)
        let line = try #require(try traceLines(dir).first)
        #expect(line["engine"] as? String == "apple" && line["host"] == nil && line["status"] as? String == "ok")
        #expect(!String(describing: line).contains("spät"))
    }
}

/// Upload außerhalb der Reihe: eine neue Aufnahme wartet nie auf den Server; Sprechtaste/Esc brechen die Erkennung ab,
/// sonst kommt jedes Ergebnis an.
@Suite struct RecognitionTests {
    let endpoint = VoiceSettings.STT(engine: .openAICompatible, url: "http://whisper.local:8080", model: "m")

    @Test func hangingUploadDoesNotBlockNextRecording() async throws {
        let remote = PendingTranscriber()
        let input = VoiceInput(apple: FakeTranscriber(), config: { endpoint }, makeEndpoint: { _ in remote })
        _ = try await input.start(locale: Locale(identifier: "de-DE"))
        guard case .pending(let work) = try await input.stop() else { Issue.record("kein Upload"); return }
        // Der Server hängt noch, die nächste Aufnahme startet trotzdem gleich.
        _ = try await input.start(locale: Locale(identifier: "de-DE"))
        #expect(remote.starts == 2 && remote.stops == 1)
        let runner = RecognitionRunner()
        var results: [String] = []
        runner.run(work) { if case .success(let t) = $0 { results.append(t) } }
        #expect(runner.isWaiting)
        await remote.gate.open("Mach ein Ticket")
        while runner.isWaiting { try await Task.sleep(for: .milliseconds(5)) }
        #expect(results == ["Mach ein Ticket"])
    }

    @Test func cancelDropsTheResultAndEndsTheUpload() async throws {
        let gate = Gate()
        let runner = RecognitionRunner()
        var delivered = 0
        let ended = Flag()
        runner.run({
            do { return try await gate.wait() } catch { await ended.set(); throw error }
        }) { _ in delivered += 1 }
        try await Task.sleep(for: .milliseconds(20))
        #expect(runner.cancel() && !runner.isWaiting)
        while await !ended.value { try await Task.sleep(for: .milliseconds(5)) }
        await gate.open("zu spät")
        try await Task.sleep(for: .milliseconds(30))
        #expect(delivered == 0 && !runner.cancel())
    }

    @Test func newRecognitionReplacesOldAndErrorsArrive() async throws {
        let old = Gate()
        let runner = RecognitionRunner()
        var results: [Result<String, any Error>] = []
        runner.run({ try await old.wait() }) { results.append($0) }
        runner.run({ throw VoiceFailure("Spracherkennung: whisper.local:8080 ist nicht erreichbar.") }) { results.append($0) }
        while runner.isWaiting { try await Task.sleep(for: .milliseconds(5)) }
        await old.open("alt")
        try await Task.sleep(for: .milliseconds(30))
        #expect(results.count == 1)
        guard case .failure(let e)? = results.first else { Issue.record("kein Fehler"); return }
        #expect((e as? VoiceFailure)?.message == "Spracherkennung: whisper.local:8080 ist nicht erreichbar.")
    }

    /// Abbruch: Zeile `stt` mit Status `cancelled`, kein Fehler für die Insel.
    @Test func cancelledUploadIsTracedAsCancelled() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-voice-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let remote = PendingTranscriber()
        let input = VoiceInput(apple: FakeTranscriber(), config: { endpoint }, makeEndpoint: { _ in remote })
        input.trace = TraceLog(directory: dir, enabled: true)
        _ = try await input.start(locale: Locale(identifier: "de-DE"))
        guard case .pending(let work) = try await input.stop() else { Issue.record("kein Upload"); return }
        let task = Task { try await work() }
        try await Task.sleep(for: .milliseconds(20))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        let line = try #require(try traceLines(dir).first)
        #expect(line["kind"] as? String == "stt" && line["status"] as? String == "cancelled")
    }
}

actor Flag {
    private(set) var value = false
    func set() { value = true }
}

@Suite struct VoiceOutputTests {
    /// Sprechtaste oder Esc zwischen Antwort und Start des Vorlese-Tasks: nichts wird gelesen.
    @Test func stopBeforeTheTaskStartsPreventsSpeaking() async throws {
        let apple = FakeSpeaker()
        let out = VoiceOutput(config: { VoiceSettings.TTS(engine: .apple) }, makeApple: { _ in apple }, makeEndpoint: { _ in FakeSpeaker() })
        let mark = out.mark()
        out.stop()
        try await out.speak("Hallo", language: "de-DE", mark: mark)
        #expect(apple.spoken.isEmpty)
        try await out.speak("Hallo", language: "de-DE", mark: out.mark())
        #expect(apple.spoken.map(\.0) == ["Hallo"])
    }

    /// Ein unterbrochener Abruf (Abbruch) ist kein Fehler.
    @Test func cancellationIsNoError() async throws {
        let remote = FakeSpeaker()
        remote.error = CancellationError()
        let out = VoiceOutput(config: { VoiceSettings.TTS(engine: .openAICompatible, url: "http://kokoro.local:8880") },
                              makeApple: { _ in FakeSpeaker() }, makeEndpoint: { _ in remote })
        try await out.speak("Hallo", language: "de-DE")
    }

    @Test func offSpeaksNothingAppleAndEndpointArePicked() async throws {
        var tts = VoiceSettings.TTS()
        let apple = FakeSpeaker(), remote = FakeSpeaker()
        let out = VoiceOutput(config: { tts }, makeApple: { _ in apple }, makeEndpoint: { _ in remote })
        try await out.speak("Hallo", language: "de-DE")
        #expect(apple.spoken.isEmpty && remote.spoken.isEmpty)
        tts.engine = .apple
        try await out.speak("Eins", language: "de-DE")
        tts = VoiceSettings.TTS(engine: .openAICompatible, url: "http://kokoro.local:8880")
        try await out.speak("Zwei", language: "de-DE")
        #expect(apple.spoken.map(\.0) == ["Eins"] && remote.spoken.map(\.0) == ["Zwei"])
        #expect(apple.stops == 1) // die neue Antwort beendet die alte
        out.stop()
        #expect(remote.stops == 1 && !out.isSpeaking)
    }

    /// Eine Zeile `tts` je Antwort: `ms` bis zum Beginn der Wiedergabe; scheitert ein späterer Satz, dessen Status und der
    /// Inseltext wie beim ersten.
    @Test func traceLineAndLaterFailure() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-voice-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let remote = FakeSpeaker()
        remote.startAfter = .milliseconds(20)
        remote.error = VoiceEndpointError.http(status: 500, message: "boom")
        remote.failAfterStart = true
        let out = VoiceOutput(config: { VoiceSettings.TTS(engine: .openAICompatible, url: "http://kokoro.local:8880") },
                              makeApple: { _ in FakeSpeaker() }, makeEndpoint: { _ in remote })
        out.trace = TraceLog(directory: dir, enabled: true)
        var starts = 0
        let begun = ContinuousClock.now
        await #expect(throws: VoiceFailure("Vorlesen: kokoro.local:8880 meldet HTTP 500: boom")) {
            try await out.speak("Eins. Zwei.", language: "de-DE", started: { starts += 1 })
        }
        let elapsed = ContinuousClock.now - begun
        #expect(starts == 1)
        let lines = try traceLines(dir)
        #expect(lines.count == 1)
        let line = try #require(lines.first)
        let ms = try #require(line["ms"] as? Int)
        #expect(line["kind"] as? String == "tts" && line["status"] as? String == "http 500")
        #expect(ms >= 20 && .milliseconds(ms) <= elapsed) // gemessen, nicht geschätzt; ohne feste Obergrenze (Last)
    }

    /// Andere Fehler kommen ebenfalls als fertiger Inseltext; wurde vor dem Fehler unterbrochen (Sprechtaste, Esc) oder durch eine
    /// neue Antwort ersetzt, kommt keiner.
    @Test func otherErrorsBecomeIslandTextUnlessInterrupted() async throws {
        let remote = FakeSpeaker()
        remote.error = VoiceEndpointError.badResponse
        let out = VoiceOutput(config: { VoiceSettings.TTS(engine: .openAICompatible, url: "http://kokoro.local:8880") },
                              makeApple: { _ in FakeSpeaker() }, makeEndpoint: { _ in remote })
        await #expect(throws: VoiceFailure("Vorlesen: unerwartete Antwort von kokoro.local:8880.")) {
            try await out.speak("Hallo", language: "de-DE")
        }
        remote.error = CocoaError(.fileReadUnknown)
        await #expect(throws: VoiceFailure.self) { try await out.speak("Hallo", language: "de-DE") }
        remote.error = VoiceEndpointError.unreachable("x")
        remote.failAfterStart = true
        remote.beforeFailing = { out.stop() }
        try await out.speak("Hallo", language: "de-DE")
    }

    @Test func endpointErrorNamesHost() async throws {
        let remote = FakeSpeaker()
        remote.error = VoiceEndpointError.timedOut
        let out = VoiceOutput(config: { VoiceSettings.TTS(engine: .openAICompatible, url: "http://kokoro.local:8880") },
                              makeApple: { _ in FakeSpeaker() }, makeEndpoint: { _ in remote })
        await #expect(throws: VoiceFailure("Vorlesen: kokoro.local:8880 hat nicht rechtzeitig geantwortet.")) {
            try await out.speak("Hallo", language: "de-DE")
        }
    }
}

/// Antwortet nie: der Endpunkt „rechnet“ noch, als die Sprechtaste gedrückt wird.
nonisolated final class HangingURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var started = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.started += 1 }
    override func stopLoading() {}
}

@Suite struct EndpointSpeakerTests {
    /// Sprechtaste (stop) während der Abfrage des ersten Satzes: `speak` endet ohne Fehler, es wird nichts abgespielt, nichts
    /// läuft mehr, die übrigen Sätze werden nie angefragt.
    @Test func pushToTalkInterruptsWhileFetching() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HangingURLProtocol.self]
        let client = VoiceClient(timeout: 30, session: URLSession(configuration: config), key: { _ in nil })
        let speaker = EndpointSpeaker(settings: VoiceSettings.TTS(engine: .openAICompatible, url: "http://kokoro.local:8880"), client: client)
        let before = HangingURLProtocol.started
        let task = Task {
            try await speaker.speak("Die Antwort ist **lang** und hat mehrere Sätze. Der zweite Satz kommt danach. Und hier der dritte Satz.",
                                    language: "de-DE")
        }
        while !speaker.isSpeaking { await Task.yield() }
        while HangingURLProtocol.started == before { try await Task.sleep(for: .milliseconds(5)) } // Anfrage läuft wirklich
        #expect(speaker.isSpeaking)
        speaker.stop()
        try await task.value
        #expect(!speaker.isSpeaking)
        try await Task.sleep(for: .milliseconds(50))
        #expect(HangingURLProtocol.started == before + 1)
    }

    /// Sprechtempo für Apple: 1 ist Apples Standard, begrenzt auf Apples Bereich.
    @Test func appleRate() {
        #expect(AppleSpeaker.utteranceRate(1) == AVSpeechUtteranceDefaultSpeechRate)
        #expect(AppleSpeaker.utteranceRate(1.5) > AVSpeechUtteranceDefaultSpeechRate)
        #expect(AppleSpeaker.utteranceRate(0.8) < AVSpeechUtteranceDefaultSpeechRate)
        #expect(AppleSpeaker.utteranceRate(9) <= AVSpeechUtteranceMaximumSpeechRate)
        #expect(AppleSpeaker.utteranceRate(-1) >= AVSpeechUtteranceMinimumSpeechRate)
    }
}

@Suite struct VoiceViewModelTests {
    func make(rules: ApprovalRules? = nil, transcriber: FakeTranscriber = FakeTranscriber(), speaker: FakeSpeaker = FakeSpeaker(),
              secrets: [String] = []) async throws -> (VoiceViewModel, SettingsViewModel, URL) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-voice-\(UUID().uuidString)/settings.json")
        let store = SettingsStore(fileURL: url)
        await store.load()
        let settings = SettingsViewModel(store: store, llm: StubLLM(models: []), rules: rules)
        let fake = FakeSecrets()
        for n in secrets { fake.store[n] = "x" }
        let vm = VoiceViewModel(settings: settings, makeTranscriber: { _ in transcriber }, makeSpeaker: { _ in speaker }, secrets: fake,
                                appleVoices: { _ in [AppleVoice(id: "anna", name: "Anna")] }, recordFor: .milliseconds(10))
        await vm.reload()
        return (vm, settings, url)
    }

    /// Im Reiter gesetzt = bestätigt: gilt sofort in den Regeln, ohne Frage.
    @Test func endpointFromTheTabIsConfirmed() async throws {
        let rules = ApprovalRules()
        let (vm, _, url) = try await make(rules: rules)
        await vm.setSTTEngine(.openAICompatible)
        await vm.setURL(" http://whisper.local:8080 ", for: .stt)
        #expect(rules.effective.voice.stt.target == "http://whisper.local:8080" && rules.pending == nil)
        let file = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let stt = try #require((file["voice"] as? [String: Any])?["stt"] as? [String: Any])
        #expect(stt["engine"] as? String == "openai-compatible" && stt["url"] as? String == "http://whisper.local:8080")
        #expect(vm.sttNotice == "Deine Aufnahme wird an whisper.local:8080 gesendet.")
        #expect(vm.ttsNotice == nil)
    }

    @Test func invalidURLIsNotSaved() async throws {
        let (vm, _, _) = try await make()
        await vm.setURL("ftp://whisper.local", for: .stt)
        #expect(vm.urlError == "Nur http- oder https-Adressen mit Host, ohne Benutzername und Passwort.")
        #expect(vm.voice.stt.url == "")
        await vm.setURL("", for: .stt)
        #expect(vm.urlError == nil)
    }

    @Test func noticesAndKeyHint() async throws {
        let (vm, _, _) = try await make(secrets: [VoiceClient.ttsKeyName])
        await vm.setTTSEngine(.openAICompatible)
        await vm.setURL("https://tts.example.com", for: .tts)
        #expect(vm.ttsNotice == "Der Antworttext wird an tts.example.com gesendet.")
        #expect(vm.keyNotice(.tts) == "Mit API-Schlüssel aus dem Schlüsselbund (Secret LOTSE_TTS_KEY).")
        #expect(vm.keyNotice(.stt) == "Ohne API-Schlüssel. Braucht der Server einen, lege im Reiter „MCP-Server“ das Secret LOTSE_STT_KEY an.")
    }

    @Test func appleVoicePerLanguage() async throws {
        let (vm, settings, _) = try await make()
        await settings.setLanguage(.de)
        await vm.reload()
        await vm.setAppleVoice("anna")
        #expect(settings.settings.voice.tts.appleVoices == ["de": "anna"] && vm.selectedAppleVoice == "anna")
        await vm.setAppleVoice(nil)
        #expect(vm.selectedAppleVoice == nil)
    }

    @Test func testButtonsShowResult() async throws {
        let speaker = FakeSpeaker()
        let (vm, _, _) = try await make(transcriber: FakeTranscriber(.success("Eins zwei drei")), speaker: speaker)
        await vm.testSTT()
        #expect(vm.sttTest == .done("Erkannt: „Eins zwei drei“"))
        await vm.testTTS()
        #expect(speaker.spoken.isEmpty && vm.ttsTest == .idle) // Vorlesen ist aus
        await vm.setTTSEngine(.apple)
        await vm.testTTS()
        #expect(speaker.spoken.map(\.0) == [VoiceViewModel.sampleSentence(AppLanguage(code: vm.language) ?? .en)] && vm.ttsTest == .done("Spricht."))
    }

    /// Sprechtempo im Reiter: gerundet, begrenzt, gespeichert und sofort wirksam; Anzeige im Format der Oberflächensprache.
    @Test func rateIsSavedAndShown() async throws {
        let rules = ApprovalRules()
        let (vm, _, url) = try await make(rules: rules)
        await vm.setRate(1.2000000000000002)
        #expect(vm.voice.tts.rate == 1.2 && rules.effective.voice.tts.rate == 1.2 && rules.pending == nil)
        let file = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(((file["voice"] as? [String: Any])?["tts"] as? [String: Any])?["rate"] as? Double == 1.2)
        await vm.setRate(7)
        #expect(vm.voice.tts.rate == 2)
        #expect(VoiceViewModel.rateText(1.2, language: .de) == "1,2×" && VoiceViewModel.rateText(1.25, language: .en) == "1.25×")
        #expect(VoiceViewModel.rateText(1, language: .fr) == "1,0×")
    }

    /// Eigene Wörter im Reiter: Speichern gilt sofort, ein angefangener Text bleibt beim Neuladen; „Testen“ nutzt die Liste.
    @Test func wordsAreSavedAndUsedByTheTest() async throws {
        let transcriber = FakeTranscriber(.success("Ticketshop 59 ist kaputt"))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-voice-\(UUID().uuidString)/settings.json")
        let store = SettingsStore(fileURL: url)
        await store.load()
        let settings = SettingsViewModel(store: store, llm: StubLLM(models: []))
        let words = InMemoryWords(WordsState(text: "SHOP-59\n", waiting: true))
        let vm = VoiceViewModel(settings: settings, makeTranscriber: { _ in transcriber }, makeSpeaker: { _ in FakeSpeaker() },
                                secrets: FakeSecrets(), appleVoices: { _ in [] }, words: words, recordFor: .milliseconds(10))
        var changed = 0
        vm.onWordsChanged = { changed += 1 }
        await vm.reload()
        #expect(vm.words == WordsState(text: "SHOP-59\n", waiting: true) && vm.wordsDraft == "SHOP-59\n")
        vm.wordsDraft = "SHOP-59\nTicketshop 59 → SHOP-59\nPORT →\n"
        await vm.reloadWords()
        #expect(vm.wordsDraft == "SHOP-59\nTicketshop 59 → SHOP-59\nPORT →\n") // angefangen: bleibt
        await vm.saveWords()
        #expect(changed == 1 && vm.wordsError == nil && vm.words == WordsState(text: "SHOP-59\nTicketshop 59 → SHOP-59\nPORT →\n"))
        #expect(vm.wordList.problems == [.emptySide(line: 3)])
        await vm.testSTT()
        #expect(transcriber.terms == [["SHOP-59"]] && vm.sttTest == .done("Erkannt: „SHOP-59 ist kaputt“"))
        vm.wordsDraft = String(repeating: "x", count: WordList.maxBytes + 1)
        await vm.saveWords()
        #expect(changed == 1 && vm.wordsError == "Nicht gespeichert: Zu groß: höchstens 64 KB.")
    }

    @Test func failingTestShowsMessage() async throws {
        let failing = FakeTranscriber(.failure(VoiceEndpointError.unreachable("x")))
        let (vm, _, _) = try await make(transcriber: failing)
        await vm.setSTTEngine(.openAICompatible)
        await vm.setURL("http://whisper.local:8080", for: .stt)
        await vm.testSTT()
        #expect(vm.sttTest == .failed("Spracherkennung: whisper.local:8080 ist nicht erreichbar."))
        #expect(failing.cancels == 1)
    }
}
