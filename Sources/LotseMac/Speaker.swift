import AVFoundation
import LotseCore

/// Liest mit Apples Stimmen auf dem Gerät vor (AVSpeechSynthesizer). Stimme je Sprache aus `voice`, sonst die Standardstimme;
/// Sprechtempo aus `rate` (`VoiceSettings.TTS.rate`).
public final class AppleSpeaker: Speaking {
    private let synthesizer = AVSpeechSynthesizer()
    private let voice: (String) -> String?
    private let rate: Double

    /// `voice`: gewählte Stimmen-Kennung für eine Sprache (nil = Standard).
    public init(voice: @escaping (String) -> String? = { _ in nil }, rate: Double = 1) {
        self.voice = voice
        self.rate = rate
    }

    public var isSpeaking: Bool { synthesizer.isSpeaking }

    public func speak(_ text: String, language: String, started: @escaping @MainActor () -> Void) async throws {
        stop()
        let plain = SpeechText.plain(text)
        guard !plain.isEmpty else { return }
        let utterance = AVSpeechUtterance(string: plain)
        utterance.voice = Self.voice(id: voice(language), language: language)
        utterance.rate = Self.utteranceRate(rate)
        synthesizer.speak(utterance)
        started()
    }

    public func stop() { synthesizer.stopSpeaking(at: .immediate) }

    /// Sprechtempo als `AVSpeechUtterance.rate`: 1 ist Apples Standard, das Vielfache davon (0,8 → 0,4, 2 → 1,0), begrenzt auf
    /// Apples kleinsten und größten Wert.
    static func utteranceRate(_ rate: Double) -> Float {
        let r = Float(VoiceSettings.TTS.clampedRate(rate)) * AVSpeechUtteranceDefaultSpeechRate
        return min(max(r, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
    }

    /// Die gewählte Stimme, wenn es sie gibt und sie zur Sprache passt; sonst die Standardstimme der Sprache.
    static func voice(id: String?, language: String) -> AVSpeechSynthesisVoice? {
        if let id, let v = AVSpeechSynthesisVoice(identifier: id),
           VoiceEndpoint.languageCode(v.language) == VoiceEndpoint.languageCode(language) { return v }
        return AVSpeechSynthesisVoice(language: language)
    }

    /// Installierte Stimmen einer Sprache, für die Auswahl im Reiter.
    public static func voices(for language: String) -> [AppleVoice] {
        let code = VoiceEndpoint.languageCode(language)
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { VoiceEndpoint.languageCode($0.language) == code }
            .map { AppleVoice(id: $0.identifier, name: "\($0.name) (\($0.language))") }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

public struct AppleVoice: Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

/// Liest über einen OpenAI-kompatiblen Server vor (`/v1/audio/speech`, WAV), Satz für Satz (`SpeechParts`,
/// `ReadAloudPipeline`): der erste Satz spielt, sobald er da ist, die nächsten werden währenddessen geholt. Wiedergabe mit
/// AVAudioPlayer im Sprechtempo `settings.rate` (Tonhöhe bleibt). Kommt Audio erst nach `stop()` (Sprechtaste), wird es
/// verworfen (`ReadAloudMachine`).
public final class EndpointSpeaker: Speaking {
    private let settings: VoiceSettings.TTS
    private let client: VoiceClient
    private var machine = ReadAloudMachine()
    private var player: AVAudioPlayer?
    private let delegate = PlayerDelegate()
    /// Wartet auf das Ende des laufenden Teils.
    private var playback: CheckedContinuation<Void, Error>?
    private var task: Task<Void, Error>?

    public init(settings: VoiceSettings.TTS, client: VoiceClient) {
        self.settings = settings
        self.client = client
        delegate.ended = { [weak self] ref, ok in self?.ended(ref, ok: ok) }
    }

    public var isSpeaking: Bool { machine.isActive }

    public func speak(_ text: String, language: String, started: @escaping @MainActor () -> Void) async throws {
        stop()
        let plain = String(SpeechText.plain(text).prefix(VoiceClient.maxSpeechCharacters))
        let parts = SpeechParts.split(plain, language: language)
        guard !parts.isEmpty else { return }
        let id = machine.begin()
        let client = client, settings = settings
        let run = Task { [weak self] in
            try await ReadAloudPipeline.run(parts, fetch: { try await client.speech(text: $0, settings: settings) }) { i, data in
                guard let self else { throw CancellationError() }
                try await self.play(data, id: id, started: i == 0 ? started : nil)
            }
        }
        task = run
        do {
            try await withTaskCancellationHandler { try await run.value } onCancel: { run.cancel() }
            machine.finished(id)
        } catch {
            let interrupted = !machine.runs(id) // `stop` oder ersetzt: kein Fehler
            machine.finished(id)
            if interrupted { return }
            throw error
        }
    }

    public func stop() {
        machine.interrupt()
        task?.cancel()
        task = nil
        stopPlayback()
    }

    /// Spielt einen Teil und kehrt an seinem Ende zurück; spät eintreffendes Audio (abgebrochen oder ersetzt) spielt nicht.
    private func play(_ data: Data, id: Int, started: (@MainActor () -> Void)?) async throws {
        guard machine.audioReady(id) else { throw CancellationError() }
        let p: AVAudioPlayer
        do { p = try AVAudioPlayer(data: data) } catch { throw VoiceEndpointError.badResponse }
        p.enableRate = true
        p.rate = Float(settings.rate)
        p.delegate = delegate
        p.prepareToPlay()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                guard !Task.isCancelled else { c.resume(throwing: CancellationError()); return }
                playback = c
                player = p
                if p.play() { started?() } else { finish(throwing: VoiceEndpointError.badResponse) }
            }
        } onCancel: {
            // Aufrufer abgebrochen; nach `stop()` (schon gestoppt) oder einem neuen Auftrag nichts mehr anfassen.
            Task { @MainActor [weak self] in if let self, self.machine.runs(id) { self.stopPlayback() } }
        }
    }

    private func stopPlayback() {
        player?.stop()
        player = nil
        finish(throwing: CancellationError())
    }

    /// Ende eines Teils (vom Delegate); nur für den Player, der gerade spielt.
    private func ended(_ ref: ObjectIdentifier, ok: Bool) {
        guard let player, ObjectIdentifier(player) == ref else { return }
        self.player = nil
        finish(throwing: ok ? nil : VoiceEndpointError.badResponse)
    }

    private func finish(throwing error: Error?) {
        guard let c = playback else { return }
        playback = nil
        if let error { c.resume(throwing: error) } else { c.resume() }
    }
}

/// Meldet das Ende eines AVAudioPlayer auf dem Main Actor weiter.
private final class PlayerDelegate: NSObject, AVAudioPlayerDelegate {
    var ended: ((ObjectIdentifier, Bool) -> Void)?

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let ref = ObjectIdentifier(player)
        Task { @MainActor in self.ended?(ref, flag) }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        let ref = ObjectIdentifier(player)
        Task { @MainActor in self.ended?(ref, false) }
    }
}

/// Vorlesen der App: wählt je Antwort die Engine aus der wirksamen Einstellung (`config`); „aus“ liest nichts. Schreibt je
/// Antwort eine Zeile `tts` ins Messprotokoll, wenn sie zu Ende ist: `ms` bis zum Beginn der Wiedergabe (beim Endpunkt also bis
/// der erste Satz spielt; begann sie nie, bis zum Ende), `status` ok, stopped oder der Fehler, auch eines späteren Satzes.
/// Fehler kommen als `VoiceFailure` mit fertigem Text für die Insel; Unterbrechen (`stop`, neue Antwort) ist keiner.
public final class VoiceOutput: Speaking {
    private let config: () -> VoiceSettings.TTS
    private let makeApple: (VoiceSettings.TTS) -> any Speaking
    private let makeEndpoint: (VoiceSettings.TTS) -> any Speaking
    private var current: (any Speaking)?
    /// Zählt jedes `stop()` hoch; eine Marke von vorher (`mark()`) liest dann nichts mehr vor.
    private var generation = 0
    public var trace: TraceLog?

    public init(config: @escaping () -> VoiceSettings.TTS, makeApple: @escaping (VoiceSettings.TTS) -> any Speaking,
                makeEndpoint: @escaping (VoiceSettings.TTS) -> any Speaking) {
        self.config = config
        self.makeApple = makeApple
        self.makeEndpoint = makeEndpoint
    }

    public var isSpeaking: Bool { current?.isSpeaking == true }

    /// Beim Eintreffen der Antwort (synchron) merken; `speak(_:language:mark:)` liest nur, wenn seitdem nichts gestoppt hat
    /// (Sprechtaste oder Esc, bevor der Task zum Vorlesen lief).
    public func mark() -> Int { generation }

    public func speak(_ text: String, language: String, mark: Int) async throws {
        guard mark == generation else { return }
        try await speak(text, language: language)
    }

    public func speak(_ text: String, language: String, started: @escaping @MainActor () -> Void) async throws {
        stop()
        let tts = config()
        let speaker: any Speaking
        switch tts.engine {
        case .off: return
        case .apple: speaker = makeApple(tts)
        case .openAICompatible: speaker = makeEndpoint(tts)
        }
        current = speaker
        let begin = ContinuousClock.now
        let playing = StartTime()
        let host = tts.engine == .openAICompatible ? VoiceEndpoint.host(tts.url) : nil
        func log(_ status: String) async {
            let ms = Int(((playing.at ?? ContinuousClock.now) - begin) / .milliseconds(1))
            await trace?.voice("tts", engine: tts.engine.rawValue, host: host, ms: ms, status: status)
        }
        do {
            try await speaker.speak(text, language: language, started: {
                if playing.at == nil { playing.at = ContinuousClock.now }
                started()
            })
            await log(current === speaker ? "ok" : "stopped")
        } catch is CancellationError {
            await log("stopped") // unterbrochen: kein Fehler
        } catch {
            await log((error as? VoiceEndpointError)?.traceStatus ?? "error")
            // Inzwischen unterbrochen (Sprechtaste, Esc) oder durch eine neue Antwort ersetzt: kein Fehler mehr für die Insel.
            guard current === speaker else { return }
            throw error as? VoiceFailure ?? VoiceFailure(VoiceTexts.failure(error, kind: .tts, host: host ?? "?"))
        }
    }

    public func stop() {
        generation += 1
        current?.stop()
        current = nil
    }
}

/// Wann die Wiedergabe begann (fürs Messprotokoll).
private final class StartTime {
    var at: ContinuousClock.Instant?
}
