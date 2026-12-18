import Foundation
import os
import Testing
@testable import LotseCore

/// Zwischentext für Endpunkte: Takt, feste Wörter, nie zwei Anfragen zugleich, nach dem Loslassen zählt nichts mehr.
/// Ohne Server und Mikrofon: falscher Transkribierer, falsche Uhr.
@Suite struct InterimTranscriptionTests {
    static let rate = Double(WAV.sampleRate)

    static func speech(_ seconds: Double) -> [Float] {
        (0..<Int(seconds * rate)).map { Float(0.3 * sin(Double($0) * 0.05)) }
    }

    static func silence(_ seconds: Double) -> [Float] { [Float](repeating: 0, count: Int(seconds * rate)) }

    // MARK: Takt

    @Test func scheduleWaitsForAudioPeriodAndNewSpeech() {
        var s = InterimSchedule()
        let second = Int(Self.rate)
        #expect(!s.isDue(now: 0, samples: second / 2, newIsSilent: false)) // unter 1 s
        #expect(s.isDue(now: 0, samples: second, newIsSilent: false))
        #expect(!s.isDue(now: 0, samples: second, newIsSilent: true)) // nur Stille
        s.started(now: 0, samples: second)
        #expect(!s.isDue(now: 5, samples: 3 * second, newIsSilent: false)) // eine läuft noch
        s.replied(now: 0.5)
        #expect(!s.isDue(now: 0.79, samples: 3 * second, newIsSilent: false)) // 0,8 s nach dem Start
        #expect(!s.isDue(now: 1.1, samples: 3 * second, newIsSilent: false)) // 0,7 s nach der Antwort
        #expect(s.isDue(now: 1.2, samples: 3 * second, newIsSilent: false))
        #expect(!s.isDue(now: 1.2, samples: second + second / 4, newIsSilent: false)) // nur 0,25 s neu
        #expect(!s.isDue(now: 1.2, samples: 21 * second, newIsSilent: false)) // über 20 s: Zwischentext bleibt stehen
    }

    // MARK: Feste Wörter

    @Test func wordsTwoPassesAgreeOnAreStable() {
        var a = InterimAgreement()
        #expect(a.add("Schau dir") == LiveTranscript(stable: "", volatile: "Schau dir"))
        #expect(a.add("Schau dir das an") == LiveTranscript(stable: "Schau dir", volatile: " das an"))
        // Groß/klein und Satzzeichen zählen nicht; gezeigt wird der neueste Durchlauf.
        #expect(a.add("schau, dir das Ann") == LiveTranscript(stable: "schau, dir das", volatile: " Ann"))
        // Ein neuer Durchlauf kann Festes zurücknehmen (LocalAgreement vergleicht nur mit dem vorigen).
        #expect(a.add("Schaut dir das an") == LiveTranscript(stable: "", volatile: "Schaut dir das an"))
        #expect(a.add("Schaut dir das an") == LiveTranscript(stable: "Schaut dir das an", volatile: ""))
    }

    // MARK: Ablauf

    final class Clock: Sendable {
        let time = OSAllocatedUnfairLock(initialState: 0.0)
        func callAsFunction() -> Double { time.withLock { $0 } }
        func set(_ t: Double) { time.withLock { $0 = t } }
    }

    final class Updates: Sendable {
        let list = OSAllocatedUnfairLock(initialState: [LiveTranscript]())
        func add(_ t: LiveTranscript) { list.withLock { $0.append(t) } }
        var all: [LiveTranscript] { list.withLock { $0 } }
    }

    @Test func updatesFromSuccessivePasses() async {
        let clock = Clock(), updates = Updates()
        let replies = OSAllocatedUnfairLock(initialState: ["Schau dir", "Schau dir das an"])
        let interim = InterimTranscription(transcribe: { _ in replies.withLock { $0.removeFirst() } },
                                           clock: { clock() }, onUpdate: { updates.add($0) })
        #expect(await interim.tick(samples: Self.speech(1.2)))
        await interim.settle()
        clock.set(1.0)
        #expect(await interim.tick(samples: Self.speech(2.0)))
        await interim.settle()
        #expect(updates.all == [LiveTranscript(stable: "", volatile: "Schau dir"), LiveTranscript(stable: "Schau dir", volatile: " das an")])
        #expect(await interim.requests == 2)
    }

    @Test func neverTwoInFlightAndSilenceSendsNothing() async {
        let clock = Clock(), updates = Updates()
        let started = OSAllocatedUnfairLock(initialState: 0)
        let interim = InterimTranscription(transcribe: { _ in
            started.withLock { $0 += 1 }
            try await Task.sleep(for: .seconds(30))
            return "zu spät"
        }, clock: { clock() }, onUpdate: { updates.add($0) })
        #expect(await interim.tick(samples: Self.speech(1.2)))
        for step in 1...20 {
            clock.set(Double(step))
            #expect(await !interim.tick(samples: Self.speech(1.2 + Double(step))))
        }
        // Loslassen: die laufende bricht ab, ihr Ergebnis zählt nicht, danach startet nichts mehr.
        await interim.stop()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(updates.all.isEmpty)
        #expect(await !interim.tick(samples: Self.speech(5)))
        #expect(started.withLock { $0 } == 1)
        #expect(await interim.requests == 1)

        let quiet = InterimTranscription(transcribe: { _ in "erfunden" }, clock: { clock() }, onUpdate: { updates.add($0) })
        #expect(await !quiet.tick(samples: Self.silence(2)))
        #expect(await !quiet.tick(samples: Self.speech(0.5) + Self.silence(0.1)))
    }

    @Test func errorsAndEmptyTextKeepTheLastTranscript() async {
        let clock = Clock(), updates = Updates()
        let interim = InterimTranscription(transcribe: { samples in
            if samples.count < Int(1.5 * Self.rate) { throw URLError(.timedOut) }
            return "  "
        }, clock: { clock() }, onUpdate: { updates.add($0) })
        #expect(await interim.tick(samples: Self.speech(1.2)))
        await interim.settle()
        clock.set(2)
        #expect(await interim.tick(samples: Self.speech(2)))
        await interim.settle()
        #expect(updates.all.isEmpty)
        // Nach einem Fehler geht der Takt weiter.
        #expect(await interim.requests == 2)
    }

    /// Standard: Zwischentext nur bei Servern im eigenen Netz (die Aufnahme geht dann etwa jede Sekunde hinaus).
    @Test func defaultOnlyForLocalNetwork() {
        #expect(VoiceSettings.STT(engine: .openAICompatible, url: "http://192.168.1.20:8000").interimEnabled)
        #expect(VoiceSettings.STT(engine: .openAICompatible, url: "http://stt.local:8000").interimEnabled)
        #expect(!VoiceSettings.STT(engine: .openAICompatible, url: "https://stt.example").interimEnabled)
        #expect(VoiceSettings.STT(engine: .openAICompatible, url: "https://stt.example", interim: true).interimEnabled)
        #expect(!VoiceSettings.STT(engine: .openAICompatible, url: "http://10.0.0.2", interim: false).interimEnabled)
    }

    @Test func interimSettingSurvivesRoundTripAndOldFilesLoadWithoutIt() throws {
        let stt = VoiceSettings.STT(engine: .openAICompatible, url: "https://stt.example", interim: true)
        #expect(try JSONDecoder().decode(VoiceSettings.STT.self, from: JSONEncoder().encode(stt)) == stt)
        let old = try JSONDecoder().decode(VoiceSettings.STT.self, from: Data(#"{"engine":"openai-compatible","url":"http://10.0.0.2"}"#.utf8))
        #expect(old.interim == nil && old.interimEnabled)
    }
}
