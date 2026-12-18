import Foundation
import Testing
@testable import LotseCore

struct TranscribingTests {
    @Test func accumulatorJoinsFinalAndVolatile() {
        var a = TranscriptAccumulator()
        a.apply("Klick ", isFinal: false)
        #expect(a.text == "Klick ")
        a.apply("Klick auf ", isFinal: false)
        #expect(a.text == "Klick auf ")
        a.apply("Klick auf Senden. ", isFinal: true)
        #expect(a.text == "Klick auf Senden. ")
        a.apply("Und ", isFinal: false)
        #expect(a.text == "Klick auf Senden. Und ")
    }

    @Test func rmsIsClampedAndHandlesEmpty() {
        #expect([Float]().withUnsafeBufferPointer { AudioLevel.rms($0) } == 0)
        #expect([Float](repeating: 0.5, count: 4).withUnsafeBufferPointer { AudioLevel.rms($0) } == 0.5)
        #expect([Float](repeating: 3, count: 4).withUnsafeBufferPointer { AudioLevel.rms($0) } == 1)
        #expect([Float](repeating: .nan, count: 4).withUnsafeBufferPointer { AudioLevel.rms($0) } == 0)
    }
}

@Test func speechErrorMessages() {
    #expect(SpeechError.islandMessage(for: SpeechError.notAuthorized, microphoneGranted: false)
        == "Mikrofon nicht freigegeben. Erlaube es unter Datenschutz & Sicherheit → Mikrofon.")
    #expect(SpeechError.islandMessage(for: SpeechError.notAuthorized, microphoneGranted: true)
        == "Spracherkennung nicht freigegeben. Erlaube es unter Datenschutz & Sicherheit → Spracherkennung.")
    #expect(SpeechError.islandMessage(for: SpeechError.localeUnsupported("xx-YY"), microphoneGranted: true)
        == "Die Spracherkennung kennt die Sprache xx-YY nicht.")
    #expect(SpeechError.islandMessage(for: SpeechError.modelDownloadFailed("offline"), microphoneGranted: true)
        == "Sprachmodell konnte nicht geladen werden: offline")
    let other = NSError(domain: "x", code: 1, userInfo: [NSLocalizedDescriptionKey: "Tap fehlt"])
    #expect(SpeechError.islandMessage(for: other, microphoneGranted: true) == "Aufnahme fehlgeschlagen: Tap fehlt")
}
