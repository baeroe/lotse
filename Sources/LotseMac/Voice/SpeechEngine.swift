import AVFoundation
import Foundation
import LotseCore
import Speech
import ObjectiveC
import os

/// Spracherkennung nur auf dem Gerät (SpeechAnalyzer). @MainActor wegen der veränderlichen Eigenschaften;
/// alles, was auf der Audio-Queue läuft, steckt in `nonisolated`-Helfern.
@MainActor
public final class SpeechEngine: Transcribing {
    private let log = Logger(subsystem: "dev.hauss.lotse", category: "speech")
    private var session: Session?
    /// Probenaufnahme für den Prüfstand (`LOTSE_STT_SAMPLES`, docs/voice.md); sonst nil und nichts wird mitgeschrieben.
    private let recorder = STTSampleRecorder.fromEnvironment()

    public init() {}

    private struct Session {
        let engine: AVAudioEngine
        let analyzer: SpeechAnalyzer
        let input: AsyncStream<AnalyzerInput>.Continuation
        let updates: AsyncStream<TranscriptUpdate>.Continuation
        let results: Task<Void, Never>
        let state: OSAllocatedUnfairLock<State>
    }

    struct State: Sendable {
        var transcript = TranscriptAccumulator()
        var level: Float = 0
        var convertFailures = 0
        /// Nur bei Probenaufnahme: die Aufnahme in 16 kHz mono (höchstens `VoiceClient.maxSamples`).
        var samples: [Float]?
    }

    // MARK: Transcribing

    public func start(locale: Locale) async throws -> AsyncStream<TranscriptUpdate> { try await start(locale: locale, terms: []) }

    /// `terms`: eigene Wörter als `AnalysisContext.contextualStrings[.general]`, gesetzt, bevor die Analyse beginnt.
    public func start(locale: Locale, terms: [String]) async throws -> AsyncStream<TranscriptUpdate> {
        await cancel()
        try await ensureAuthorized()

        let transcriber = try await Self.makeTranscriber(locale: locale)
        let modules: [any SpeechModule] = [transcriber]
        try await Self.ensureModel(for: modules)
        let converter = try await AnalyzerInputConverter.converter(compatibleWith: modules)

        let state = OSAllocatedUnfairLock(initialState: State(samples: recorder == nil ? nil : []))
        let (updates, updatesCont) = AsyncStream<TranscriptUpdate>.makeStream(bufferingPolicy: .bufferingNewest(8))
        let (inputs, inputCont) = AsyncStream<AnalyzerInput>.makeStream()

        let context = AnalysisContext()
        if !terms.isEmpty { context.contextualStrings = [.general: terms] }
        let analyzer = SpeechAnalyzer(
            inputSequence: inputs, modules: modules,
            options: .init(priority: .userInitiated, modelRetention: .lingering), analysisContext: context)

        let results = Task { [state] in
            do {
                for try await result in transcriber.results {
                    let update = state.withLock { s -> TranscriptUpdate in
                        s.transcript.apply(String(result.text.characters), isFinal: result.isFinal)
                        return TranscriptUpdate(stable: s.transcript.finalized, volatile: s.transcript.volatile, level: s.level)
                    }
                    updatesCont.yield(update)
                }
            } catch {
                Logger(subsystem: "dev.hauss.lotse", category: "speech").error("Ergebnisse: \(error.localizedDescription)")
            }
        }

        let engine = AVAudioEngine()
        do {
            let sampler = recorder == nil ? nil : AudioConverterBox.sixteenKilohertz(from: engine.inputNode.outputFormat(forBus: 0))
            try Self.installTap(on: engine, converter: converter, sampler: sampler, input: inputCont, updates: updatesCont, state: state)
            engine.prepare()
            try engine.start()
        } catch {
            engine.inputNode.removeTap(onBus: 0)
            inputCont.finish()
            results.cancel()
            await analyzer.cancelAndFinishNow()
            updatesCont.finish()
            throw error
        }

        if let old = session { await tearDown(old) } // zweiter, gleichzeitiger start() darf keine Session verlieren
        session = Session(engine: engine, analyzer: analyzer, input: inputCont, updates: updatesCont, results: results, state: state)
        return updates
    }

    public func finish() async -> String {
        guard let s = session else { return "" }
        session = nil
        s.engine.inputNode.removeTap(onBus: 0)
        s.engine.stop()
        s.input.finish()
        do {
            try await s.analyzer.finalizeAndFinishThroughEndOfInput()
        } catch {
            log.error("Abschluss: \(error.localizedDescription)")
        }
        await s.results.value
        s.updates.finish()
        let failures = s.state.withLock { $0.convertFailures }
        if failures > 0 { log.error("\(failures) Audiopuffer konnten nicht konvertiert werden") }
        let text = s.state.withLock { $0.transcript.text }.trimmingCharacters(in: .whitespacesAndNewlines)
        if let recorder, let samples = s.state.withLock({ $0.samples }) { recorder.save(samples: samples, suggestion: text, engine: "apple") }
        return text
    }

    public func cancel() async {
        guard let s = session else { return }
        session = nil
        await tearDown(s)
    }

    private func tearDown(_ s: Session) async {
        s.engine.inputNode.removeTap(onBus: 0)
        s.engine.stop()
        s.input.finish()
        await s.analyzer.cancelAndFinishNow()
        s.results.cancel()
        s.updates.finish()
    }

    // MARK: Datei (Live-Test, Prüfstand `make stt-bench`)

    /// `terms`: eigene Wörter wie bei der Aufnahme (`AnalysisContext.contextualStrings[.general]`).
    public func transcribe(file: URL, locale: Locale, terms: [String] = []) async throws -> String {
        let transcriber = try await Self.makeTranscriber(locale: locale)
        let modules: [any SpeechModule] = [transcriber]
        try await Self.ensureModel(for: modules)

        let collector = Task {
            var acc = TranscriptAccumulator()
            for try await r in transcriber.results {
                acc.apply(String(r.text.characters), isFinal: r.isFinal)
            }
            return acc.text
        }
        do {
            let context = AnalysisContext()
            if !terms.isEmpty { context.contextualStrings = [.general: terms] }
            let analyzer = try await SpeechAnalyzer(
                inputAudioFile: AVAudioFile(forReading: file), modules: modules,
                options: .init(priority: .userInitiated, modelRetention: .lingering), analysisContext: context)
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            return try await collector.value.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            collector.cancel()
            throw error
        }
    }

    // MARK: Helfer

    private func ensureAuthorized() async throws {
        for p in [Permission.microphone, .speechRecognition] {
            if Permissions.status(p) == .notDetermined { await Permissions.request(p) }
            guard Permissions.status(p) == .granted else { throw SpeechError.notAuthorized }
        }
    }

    private static func makeTranscriber(locale: Locale) async throws -> SpeechTranscriber {
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw SpeechError.localeUnsupported(locale.identifier)
        }
        return SpeechTranscriber(locale: supported, preset: .progressiveTranscription)
    }

    private static func ensureModel(for modules: [any SpeechModule]) async throws {
        guard await AssetInventory.status(forModules: modules) != .installed else { return }
        do {
            try await AssetInventory.assetInstallationRequest(supporting: modules)?.downloadAndInstall()
        } catch {
            throw SpeechError.modelDownloadFailed(error.localizedDescription)
        }
    }

    /// Der Tap-Block läuft auf der Audio-Queue: `nonisolated`, `@Sendable`, nur Sendable-Zustand.
    private nonisolated static func installTap(
        on engine: AVAudioEngine,
        converter: AnalyzerInputConverter,
        sampler: AudioConverterBox?,
        input: AsyncStream<AnalyzerInput>.Continuation,
        updates: AsyncStream<TranscriptUpdate>.Continuation,
        state: OSAllocatedUnfairLock<State>
    ) throws {
        let box = ConverterBox(converter) // Tap-Aufrufe sind seriell, der Converter wird nur dort benutzt
        let node = engine.inputNode
        try installTapThrowing(node, format: node.outputFormat(forBus: 0)) { @Sendable buffer, time in
            let level: Float = buffer.floatChannelData.map {
                AudioLevel.rms(UnsafeBufferPointer(start: $0[0], count: Int(buffer.frameLength)))
            } ?? 0
            let update = state.withLock { s -> TranscriptUpdate in
                s.level = level
                return TranscriptUpdate(stable: s.transcript.finalized, volatile: s.transcript.volatile, level: level)
            }
            updates.yield(update)
            if let sampler, let samples = sampler.convert(buffer) {
                state.withLock { s in
                    guard let count = s.samples?.count, count < VoiceClient.maxSamples else { return }
                    s.samples?.append(contentsOf: samples.prefix(VoiceClient.maxSamples - count))
                }
            }
            do {
                for item in try box.converter.convert(buffer, at: time) { input.yield(item) }
            } catch {
                state.withLock { $0.convertFailures += 1 } // geloggt wird einmal in finish(), nicht je Puffer
            }
        }
    }

    /// `installTapOnBus:bufferSize:format:error:block:` (macOS 27) meldet ein ungültiges Format als Fehler statt als
    /// ObjC-Exception. Swift importiert die Methode als `__installTap(…error: inout ()…)` ohne Zugriff auf den NSError
    /// (Compilerfehler: "cannot convert value of type 'NSError?' to expected argument type '()'"), die alte Variante
    /// ist deprecated. Deshalb direkter Aufruf der Implementierung.
    nonisolated static func installTapThrowing(
        _ node: AVAudioNode, format: AVAudioFormat,
        block: @escaping @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void
    ) throws {
        typealias Fn = @convention(c) (
            AnyObject, Selector, UInt, UInt32, AVAudioFormat?,
            AutoreleasingUnsafeMutablePointer<NSError?>?,
            @convention(block) (AVAudioPCMBuffer, AVAudioTime) -> Void
        ) -> Bool
        let sel = sel_registerName("installTapOnBus:bufferSize:format:error:block:")
        guard let method = class_getInstanceMethod(type(of: node), sel) else {
            throw NSError(domain: "dev.hauss.lotse.speech", code: 1, userInfo: [NSLocalizedDescriptionKey: L("Audio-Tap nicht verfügbar (installTapOnBus:…error:block: fehlt)")])
        }
        let fn = unsafeBitCast(method_getImplementation(method), to: Fn.self)
        let tapBlock: @convention(block) (AVAudioPCMBuffer, AVAudioTime) -> Void = block // muss escapen, sonst Abbruch zur Laufzeit
        var error: NSError?
        if !fn(node, sel, 0, 4096, format, &error, tapBlock) {
            throw error ?? NSError(domain: "dev.hauss.lotse.speech", code: 2, userInfo: [NSLocalizedDescriptionKey: L("Audio-Tap konnte nicht installiert werden")])
        }
    }
}

private nonisolated final class ConverterBox: @unchecked Sendable {
    let converter: AnalyzerInputConverter
    init(_ c: AnalyzerInputConverter) { converter = c }
}
