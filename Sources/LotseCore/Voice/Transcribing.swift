import Foundation

/// Ein Wert des Stroms beim Zuhören: Pegel (RMS 0…1, je Mikrofon-Puffer) und der Zwischentext dazu, `stable` fest und
/// `volatile` vorläufig (Leerzeichen dazwischen setzt der Erzeuger).
public struct TranscriptUpdate: Equatable, Sendable {
    public var stable: String
    public var volatile: String
    public var level: Float // 0…1

    public init(text: String, level: Float) {
        self.init(stable: text, volatile: "", level: level)
    }

    public init(stable: String, volatile: String, level: Float) {
        self.stable = stable
        self.volatile = volatile
        self.level = level
    }

    /// Ganzer Zwischentext.
    public var text: String { stable + volatile }
    public var transcript: LiveTranscript { LiveTranscript(stable: stable, volatile: volatile) }
}

/// Spracherkennung einer Aufnahme. Apple liefert Zwischentext im Strom; ein Endpunkt fragt währenddessen wiederholt mit dem
/// wachsenden Puffer (`InterimTranscription`, wenn eingeschaltet), gilt aber nur das Ergebnis nach dem Loslassen (`finish`).
public protocol Transcribing: Sendable {
    func start(locale: Locale) async throws -> AsyncStream<TranscriptUpdate>
    /// Mit eigenen Wörtern als Hinweis an die Erkennung (`WordList.terms`; Apple: `AnalysisContext`, Endpunkt: `prompt`).
    /// Standard: ohne sie.
    func start(locale: Locale, terms: [String]) async throws -> AsyncStream<TranscriptUpdate>
    /// Beendet die Aufnahme und liefert den Endtext. Wirft, wenn die Erkennung scheitert (Endpunkt nicht erreichbar, Fehler
    /// vom Server); dann geht nichts an das Modell.
    func finish() async throws -> String
    /// Beendet die Aufnahme (Mikrofon zu) und liefert, was von der Erkennung noch aussteht. Ein Endpunkt lädt erst danach
    /// hoch (`.pending`): das läuft außerhalb der Reihe von start/finish/cancel, damit eine neue Aufnahme nie auf den Server
    /// wartet. Standard: `finish()` ganz (`.done`).
    func stop() async throws -> Recognition
    func cancel() async
    /// Zwischenanfragen der letzten Aufnahme (nur Endpunkt, für die Zeile `stt` im Protokoll); Standard 0.
    func interimRequests() async -> Int
}

extension Transcribing {
    public func interimRequests() async -> Int { 0 }
    public func stop() async throws -> Recognition { .done(try await finish()) }
    public func start(locale: Locale, terms: [String]) async throws -> AsyncStream<TranscriptUpdate> { try await start(locale: locale) }
}

/// Ergebnis von `Transcribing.stop()`: der Text steht fest, oder die Erkennung läuft noch (Upload und Antwort des Servers;
/// abbrechbar über den Task, in dem sie läuft).
public enum Recognition: Sendable {
    case done(String)
    case pending(@Sendable () async throws -> String)

    public func text() async throws -> String {
        switch self {
        case .done(let text): text
        case .pending(let work): try await work()
        }
    }
}

public enum SpeechError: Error, Equatable {
    case localeUnsupported(String)
    case notAuthorized
    case modelDownloadFailed(String)

    /// Text für die Insel. `notAuthorized` sagt nicht, welches Recht fehlt; das Mikrofon wird zuerst geprüft.
    public static func islandMessage(for error: any Error, microphoneGranted: Bool) -> String {
        if let f = error as? VoiceFailure { return f.message }
        if let e = error as? VoiceEndpointError { return VoiceTexts.failure(e, kind: .stt, host: "?") }
        return switch error as? SpeechError {
        case .notAuthorized where !microphoneGranted:
            L("Mikrofon nicht freigegeben. Erlaube es unter Datenschutz & Sicherheit → Mikrofon.")
        case .notAuthorized:
            L("Spracherkennung nicht freigegeben. Erlaube es unter Datenschutz & Sicherheit → Spracherkennung.")
        case .localeUnsupported(let id):
            L("Die Spracherkennung kennt die Sprache %@ nicht.", id)
        case .modelDownloadFailed(let reason):
            L("Sprachmodell konnte nicht geladen werden: %@", reason)
        case nil:
            L("Aufnahme fehlgeschlagen: %@", error.localizedDescription)
        }
    }
}

/// Setzt den Text aus endgültigen Ergebnissen und dem aktuellen vorläufigen zusammen.
public struct TranscriptAccumulator: Equatable, Sendable {
    public private(set) var finalized = ""
    public private(set) var volatile = ""

    public init() {}

    public var text: String { finalized + volatile }

    public mutating func apply(_ piece: String, isFinal: Bool) {
        if isFinal {
            finalized += piece
            volatile = ""
        } else {
            volatile = piece
        }
    }
}

public enum AudioLevel {
    /// Effektivwert (RMS) der Samples, auf 0…1 begrenzt.
    public static func rms(_ samples: UnsafeBufferPointer<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples { sum += s * s }
        let value = (sum / Float(samples.count)).squareRoot()
        return value.isFinite ? min(max(value, 0), 1) : 0
    }
}
