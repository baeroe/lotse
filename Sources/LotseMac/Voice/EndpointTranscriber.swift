import AVFoundation
import Foundation
import LotseCore
import os

/// Spracherkennung über einen OpenAI-kompatiblen Server: nimmt dieselbe Quelle wie Apple auf (Mikrofon über `AVAudioEngine`),
/// wandelt in 16 kHz mono und lädt die Aufnahme nach dem Loslassen hoch (`VoiceClient`). Mit Zwischentext (`STT.interimEnabled`)
/// geht der wachsende Puffer währenddessen wiederholt an denselben Server (`InterimTranscription`); nur das Ergebnis nach dem
/// Loslassen zählt. Der Strom trägt Pegel und Zwischentext.
@MainActor
public final class EndpointTranscriber: Transcribing {
    private let settings: VoiceSettings.STT
    private let client: VoiceClient
    private let log = Logger(subsystem: "dev.hauss.lotse", category: "speech")
    private var session: Session?
    /// Probenaufnahme für den Prüfstand (`LOTSE_STT_SAMPLES`, docs/voice.md); sonst nil.
    private let recorder = STTSampleRecorder.fromEnvironment()

    public init(settings: VoiceSettings.STT, client: VoiceClient) {
        self.settings = settings
        self.client = client
    }

    private struct Session {
        let engine: AVAudioEngine
        let updates: AsyncStream<TranscriptUpdate>.Continuation
        let state: OSAllocatedUnfairLock<Recording>
        let language: String
        let prompt: String
        let interim: InterimTranscription?
        let ticker: Task<Void, Never>?
    }

    struct Recording: Sendable {
        var samples: [Float] = []
        var overflowed = false
        var convertFailures = 0
        /// Neuester Zwischentext und Pegel; jeder Wert des Stroms trägt beide.
        var transcript = LiveTranscript()
        var level: Float = 0
    }

    /// Zwischenanfragen der zuletzt beendeten Aufnahme.
    private var lastInterimRequests = 0

    public func start(locale: Locale) async throws -> AsyncStream<TranscriptUpdate> { try await start(locale: locale, terms: []) }

    /// `terms`: eigene Wörter, gehen als `prompt` mit hoch (`WordList.prompt`).
    public func start(locale: Locale, terms: [String]) async throws -> AsyncStream<TranscriptUpdate> {
        await cancel()
        // Vor dem Mikrofon: eine unbrauchbare Adresse soll gleich beim Drücken auffallen, nicht erst nach dem Sprechen.
        guard VoiceEndpoint.url(settings.url, path: VoiceEndpoint.transcriptionsPath) != nil else { throw VoiceEndpointError.invalidURL }
        if Permissions.status(.microphone) == .notDetermined { await Permissions.request(.microphone) }
        guard Permissions.status(.microphone) == .granted else { throw SpeechError.notAuthorized }

        let engine = AVAudioEngine()
        let input = engine.inputNode.outputFormat(forBus: 0)
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(WAV.sampleRate), channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: input, to: target) else {
            throw NSError(domain: "dev.hauss.lotse.speech", code: 3, userInfo: [NSLocalizedDescriptionKey: L("Audioformat nicht wandelbar")])
        }
        let state = OSAllocatedUnfairLock(initialState: Recording())
        let (updates, cont) = AsyncStream<TranscriptUpdate>.makeStream(bufferingPolicy: .bufferingNewest(8))
        do {
            try Self.installTap(on: engine, converter: converter, target: target, updates: cont, state: state)
            engine.prepare()
            try engine.start()
        } catch {
            engine.inputNode.removeTap(onBus: 0)
            cont.finish()
            throw error
        }
        let language = locale.identifier, prompt = WordList.prompt(terms)
        var interim: InterimTranscription?
        var ticker: Task<Void, Never>?
        if settings.interimEnabled {
            let client = client, settings = settings
            let running = InterimTranscription(transcribe: { samples in
                try await client.transcribe(samples: samples, overflowed: false, settings: settings, language: language, prompt: prompt)
            }, onUpdate: { transcript in
                let level = state.withLock { r in
                    r.transcript = transcript
                    return r.level
                }
                cont.yield(TranscriptUpdate(stable: transcript.stable, volatile: transcript.volatile, level: level))
            })
            interim = running
            ticker = Task.detached {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(100))
                    let count = state.withLock { $0.overflowed ? -1 : $0.samples.count }
                    guard count >= 0 else { continue }
                    await running.tick(count: count) { state.withLock { $0.samples } }
                }
            }
        }
        lastInterimRequests = 0
        session = Session(engine: engine, updates: cont, state: state, language: language, prompt: prompt, interim: interim, ticker: ticker)
        return updates
    }

    public func interimRequests() async -> Int { lastInterimRequests }

    /// Zwischentext beenden: Takt aus, laufende Anfrage abbrechen, spätere Ergebnisse zählen nicht.
    private func endInterim(_ s: Session) async {
        s.ticker?.cancel()
        if let interim = s.interim {
            await interim.stop()
            lastInterimRequests = await interim.requests
        }
    }

    public func finish() async throws -> String { try await stop().text() }

    /// Mikrofon gleich zu; der Upload läuft erst in `.pending` (dort, wo der Aufrufer ihn abbrechen kann).
    public func stop() async throws -> Recognition {
        guard let s = session else { return .done("") }
        session = nil
        s.engine.inputNode.removeTap(onBus: 0)
        s.engine.stop()
        await endInterim(s)
        s.updates.finish()
        let rec = s.state.withLock { $0 }
        if rec.convertFailures > 0 { log.error("\(rec.convertFailures) Audiopuffer konnten nicht gewandelt werden") }
        let client = client, settings = settings, language = s.language, prompt = s.prompt, recorder = recorder
        return .pending {
            let text = try await client.transcribe(samples: rec.samples, overflowed: rec.overflowed, settings: settings, language: language,
                                                   prompt: prompt)
            recorder?.save(samples: rec.samples, suggestion: text, engine: "endpoint")
            return text
        }
    }

    public func cancel() async {
        guard let s = session else { return }
        session = nil
        s.engine.inputNode.removeTap(onBus: 0)
        s.engine.stop()
        await endInterim(s)
        s.updates.finish()
    }

    /// Der Tap-Block läuft auf der Audio-Queue: `nonisolated`, `@Sendable`, nur Sendable-Zustand.
    private nonisolated static func installTap(
        on engine: AVAudioEngine, converter: AVAudioConverter, target: AVAudioFormat,
        updates: AsyncStream<TranscriptUpdate>.Continuation, state: OSAllocatedUnfairLock<Recording>
    ) throws {
        let box = AudioConverterBox(converter, target) // Tap-Aufrufe sind seriell, der Wandler wird nur dort benutzt
        let node = engine.inputNode
        let limit = VoiceClient.maxSamples
        try SpeechEngine.installTapThrowing(node, format: node.outputFormat(forBus: 0)) { @Sendable buffer, _ in
            let level: Float = buffer.floatChannelData.map {
                AudioLevel.rms(UnsafeBufferPointer(start: $0[0], count: Int(buffer.frameLength)))
            } ?? 0
            let transcript = state.withLock { r in
                r.level = level
                return r.transcript
            }
            updates.yield(TranscriptUpdate(stable: transcript.stable, volatile: transcript.volatile, level: level))
            guard let samples = box.convert(buffer) else {
                state.withLock { $0.convertFailures += 1 }
                return
            }
            state.withLock { r in
                guard !r.overflowed else { return }
                let room = limit - r.samples.count
                if samples.count > room {
                    r.samples.append(contentsOf: samples.prefix(room))
                    r.overflowed = true
                } else {
                    r.samples.append(contentsOf: samples)
                }
            }
        }
    }
}

/// Wandelt Puffer des Mikrofons in 16 kHz mono Float.
nonisolated final class AudioConverterBox: @unchecked Sendable {
    let converter: AVAudioConverter
    let target: AVAudioFormat
    init(_ c: AVAudioConverter, _ t: AVAudioFormat) { converter = c; target = t }

    /// Wandler vom Format des Mikrofons nach 16 kHz mono Float; nil, wenn AVFoundation keinen baut.
    static func sixteenKilohertz(from input: AVAudioFormat) -> AudioConverterBox? {
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(WAV.sampleRate), channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: input, to: target) else { return nil }
        return AudioConverterBox(converter, target)
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> [Float]? {
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if fed { inputStatus.pointee = .noDataNow; return nil }
            fed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, let data = out.floatChannelData else { return nil }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(out.frameLength)))
    }
}
