import Foundation
import LotseCore

/// Spracherkennung der App: wählt bei jedem Start die Engine aus der wirksamen Einstellung (`config`, bestätigter Stand) und
/// führt `finish`/`cancel` an genau der gestarteten weiter. Schreibt je Aufnahme eine Zeile `stt` ins Messprotokoll.
/// Eigene Wörter (`words`, wirksamer Stand beim Start der Aufnahme): Begriffe gehen als Hinweis an die Engine, die Ersetzungen
/// gelten für den Endtext und Apples Zwischentext.
@MainActor
public final class VoiceInput: Transcribing {
    private let apple: any Transcribing
    private let config: () -> VoiceSettings.STT
    private let makeEndpoint: (VoiceSettings.STT) -> any Transcribing
    private let words: () -> WordList
    public var trace: TraceLog?
    private var active: (engine: any Transcribing, settings: VoiceSettings.STT, words: WordList)?

    public init(apple: any Transcribing, config: @escaping () -> VoiceSettings.STT,
                makeEndpoint: @escaping (VoiceSettings.STT) -> any Transcribing, words: @escaping () -> WordList = { WordList() }) {
        self.apple = apple
        self.config = config
        self.makeEndpoint = makeEndpoint
        self.words = words
    }

    public func start(locale: Locale) async throws -> AsyncStream<TranscriptUpdate> {
        await cancel()
        let stt = config()
        let list = words()
        let engine = stt.engine == .apple ? apple : makeEndpoint(stt)
        active = (engine, stt, list)
        let updates = try await engine.start(locale: locale, terms: list.terms)
        guard !list.replacements.isEmpty else { return updates }
        // Zwischentext mit denselben Ersetzungen wie der Endtext; endet mit dem Strom der Engine.
        let (mapped, cont) = AsyncStream<TranscriptUpdate>.makeStream(bufferingPolicy: .bufferingNewest(8))
        let forward = Task {
            for await u in updates { cont.yield(Self.replaced(u, list)) }
            cont.finish()
        }
        cont.onTermination = { _ in forward.cancel() }
        return mapped
    }

    public func finish() async throws -> String { try await stop().text() }

    /// Ersetzungen auf festen und vorläufigen Teil getrennt (ganze Wörter; ein Ersatz über die Grenze hinweg greift erst, wenn
    /// beide fest sind). Das Leerzeichen vor dem vorläufigen Teil bleibt.
    static func replaced(_ u: TranscriptUpdate, _ list: WordList) -> TranscriptUpdate {
        let lead = u.volatile.prefix { $0 == " " }
        return TranscriptUpdate(stable: list.apply(to: u.stable), volatile: lead + list.apply(to: String(u.volatile.dropFirst(lead.count))),
                                level: u.level)
    }

    /// Mikrofon zu; bei einem Endpunkt steht der Upload in `.pending` (läuft beim Aufrufer, abbrechbar). Fehler eines
    /// Endpunkts kommen als `VoiceFailure` mit fertigem Text (Host, Status) für die Insel; ein Abbruch als `CancellationError`.
    public func stop() async throws -> Recognition {
        guard let (engine, stt, list) = active else { return .done("") }
        active = nil
        let started = ContinuousClock.now
        let trace = trace
        let result: Recognition
        do { result = try await engine.stop() } catch {
            _ = try await Self.measured({ throw error }, stt: stt, trace: trace, started: started, interim: 0)
            return .done("")
        }
        let interim = await engine.interimRequests()
        switch result {
        case .done(let text):
            return .done(list.apply(to: try await Self.measured({ text }, stt: stt, trace: trace, started: started, interim: interim)))
        case .pending(let work):
            return .pending { list.apply(to: try await Self.measured(work, stt: stt, trace: trace, started: started, interim: interim)) }
        }
    }

    /// Erkennung samt Zeile `stt` im Messprotokoll (Dauer ab dem Loslassen).
    /// `interim`: Zwischenanfragen dieser Aufnahme; nur die Zahl steht in der Zeile, keine Zeile je Anfrage.
    nonisolated private static func measured(_ work: @Sendable () async throws -> String, stt: VoiceSettings.STT, trace: TraceLog?,
                                             started: ContinuousClock.Instant, interim: Int) async throws -> String {
        let host = stt.engine == .apple ? nil : VoiceEndpoint.host(stt.url)
        func log(_ status: String) async {
            await trace?.voice("stt", engine: stt.engine.rawValue, host: host, ms: Int((ContinuousClock.now - started) / .milliseconds(1)),
                               status: status, interim: interim > 0 ? interim : nil)
        }
        do {
            let text = try await work()
            await log(text.isEmpty ? "empty" : "ok")
            return text
        } catch is CancellationError {
            await log("cancelled")
            throw CancellationError()
        } catch let e as VoiceEndpointError {
            await log(e.traceStatus)
            throw VoiceFailure(VoiceTexts.failure(e, kind: .stt, host: host ?? "?"))
        } catch {
            await log("error")
            throw error
        }
    }

    public func cancel() async {
        guard let (engine, _, _) = active else { return }
        active = nil
        await engine.cancel()
    }
}
