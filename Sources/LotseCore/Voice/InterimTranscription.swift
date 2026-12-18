import Foundation

/// Zwischentext für einen Endpunkt (Insel-Entwurf `SWIFT.md`, „Zwischentext für den Endpunkt"): solange die Sprechtaste
/// gehalten wird, geht der wachsende Puffer wiederholt an denselben Server. Angezeigt wird immer der neueste Durchlauf; fest ist,
/// was zwei Durchläufe hintereinander an derselben Stelle liefern (`InterimAgreement`), der Rest gedämpft. Nur das Ergebnis
/// nach dem Loslassen zählt (`EndpointTranscriber.stop`), Zwischenergebnisse gehen nie an das Modell.
public actor InterimTranscription {
    public typealias Transcribe = @Sendable ([Float]) async throws -> String

    private let transcribe: Transcribe
    private let onUpdate: @Sendable (LiveTranscript) -> Void
    private let clock: @Sendable () -> Double
    private var schedule = InterimSchedule()
    private var agreement = InterimAgreement()
    private var request: Task<Void, Never>?
    private var stopped = false
    /// Gestartete Zwischenanfragen (für die eine Zeile `stt` im Protokoll).
    public private(set) var requests = 0

    /// `transcribe`: ganzer Puffer (16 kHz mono) → Text; Fehler werden verworfen. `onUpdate`: neuer Zwischentext.
    /// `clock`: Sekunden (monoton), austauschbar für Tests.
    public init(transcribe: @escaping Transcribe, clock: @escaping @Sendable () -> Double = InterimTranscription.uptime,
                onUpdate: @escaping @Sendable (LiveTranscript) -> Void) {
        self.transcribe = transcribe
        self.clock = clock
        self.onUpdate = onUpdate
    }

    public static let uptime: @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }

    /// Takt (der Aufrufer ruft etwa alle 0,1 s): startet eine Zwischenanfrage, wenn sie fällig ist. true: gestartet.
    @discardableResult
    public func tick(samples: [Float]) -> Bool { tick(count: samples.count) { samples } }

    /// Wie `tick(samples:)`; der Puffer wird nur geholt (kopiert), wenn nach Zeit und Länge eine Anfrage fällig sein kann.
    @discardableResult
    public func tick(count: Int, samples read: @Sendable () -> [Float]) -> Bool {
        guard !stopped else { return false }
        let now = clock()
        guard schedule.isDue(now: now, samples: count, newIsSilent: false) else { return false }
        let samples = read()
        let sent = min(schedule.sentSamples, samples.count)
        let newIsSilent = VoiceClient.isSilent(Array(samples[sent...]))
        guard schedule.isDue(now: now, samples: samples.count, newIsSilent: newIsSilent) else { return false }
        schedule.started(now: now, samples: samples.count)
        requests += 1
        let transcribe = transcribe
        request = Task { [weak self] in
            let text = try? await transcribe(samples)
            await self?.finished(text)
        }
        return true
    }

    /// Wartet auf die laufende Zwischenanfrage (nur für Tests).
    public func settle() async { await request?.value }

    /// Taste losgelassen oder abgebrochen: die laufende Anfrage bricht ab, spätere Ergebnisse zählen nicht.
    public func stop() {
        stopped = true
        request?.cancel()
        request = nil
    }

    private func finished(_ text: String?) {
        schedule.replied(now: clock())
        guard !stopped, let text, !text.allSatisfy(\.isWhitespace) else { return }
        onUpdate(agreement.add(text))
    }
}

/// Wann eine Zwischenanfrage fällig ist: alle 0,8 s, frühestens 0,7 s nach der letzten Antwort, nie zwei zugleich, erst ab
/// 1 s Aufnahme (auf sehr kurzen Stücken erfinden solche Modelle gern Text), nur mit mindestens 0,4 s neuem, nicht stillem Ton,
/// und höchstens bis 20 s (der ganze Puffer geht jedes Mal mit, die Summe wüchse quadratisch; danach bleibt der letzte
/// Zwischentext stehen bis zum Loslassen).
public struct InterimSchedule: Sendable {
    public static let period = 0.8, afterReply = 0.7, minNewAudio = 0.4, minAudio = 1.0, maxAudio = 20.0

    public private(set) var inFlight = false
    public private(set) var sentSamples = 0
    private var lastStart: Double?
    private var lastReply: Double?

    public init() {}

    public func isDue(now: Double, samples: Int, newIsSilent: Bool) -> Bool {
        let rate = Double(WAV.sampleRate)
        let audio = Double(samples) / rate
        guard !inFlight, audio >= Self.minAudio, audio <= Self.maxAudio else { return false }
        if let lastStart, now - lastStart < Self.period { return false }
        if let lastReply, now - lastReply < Self.afterReply { return false }
        return Double(samples - sentSamples) / rate >= Self.minNewAudio && !newIsSilent
    }

    public mutating func started(now: Double, samples: Int) {
        inFlight = true
        lastStart = now
        sentSamples = samples
    }

    public mutating func replied(now: Double) {
        inFlight = false
        lastReply = now
    }
}

/// „LocalAgreement": ein Wort gilt als fest, wenn zwei Durchläufe hintereinander es an derselben Stelle liefern (Vergleich ohne
/// Groß/klein und Satzzeichen). Gezeigt wird der neueste Durchlauf, sein fester Anfang normal, der Rest gedämpft.
public struct InterimAgreement: Sendable {
    private var previous: [String] = []

    public init() {}

    public mutating func add(_ hypothesis: String) -> LiveTranscript {
        let words = hypothesis.split(whereSeparator: \.isWhitespace).map(String.init)
        var n = 0
        while n < words.count, n < previous.count, Self.key(words[n]) == Self.key(previous[n]) { n += 1 }
        previous = words
        let stable = words[..<n].joined(separator: " ")
        let rest = words[n...].joined(separator: " ")
        return LiveTranscript(stable: stable, volatile: rest.isEmpty || stable.isEmpty ? rest : " " + rest)
    }

    static func key(_ word: String) -> String {
        String(word.lowercased().unicodeScalars.filter { !CharacterSet.punctuationCharacters.contains($0) && !CharacterSet.symbols.contains($0) })
    }
}
