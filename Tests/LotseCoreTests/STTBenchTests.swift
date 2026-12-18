import Foundation
import Testing
@testable import LotseCore

struct STTScoreTests {
    @Test func tokensDropCasePunctuationAndSplitLettersFromDigits() {
        #expect(STTScore.tokens("Mach ein Ticket in SHOP-59, bitte!") == ["mach", "ein", "ticket", "in", "shop", "59", "bitte"])
        #expect(STTScore.tokens("Gibt's was? Straße") == ["gibts", "was", "strasse"])
        #expect(STTScore.tokens("v2 um 9.30 Uhr") == ["v", "2", "um", "9", "30", "uhr"])
        #expect(STTScore.tokens("1.000 Euro und 007") == ["1000", "euro", "und", "7"])
        #expect(STTScore.tokens("20 % mehr, zwanzig Prozent") == ["20", "%", "mehr", "20", "%"])
        #expect(STTScore.tokens("  ") == [])
    }

    @Test func germanNumberWordsBecomeDigits() {
        #expect(STTScore.tokens("neunundfünfzig zwölf null eins zwo") == ["59", "12", "0", "1", "2"])
        #expect(STTScore.tokens("zweihundertdrei hundertundeins tausend dreißig") == ["203", "101", "1000", "30"])
        // Artikel und Wörter mit „und“/„hundert“ darin bleiben Wörter.
        #expect(STTScore.tokens("ein Grund jede Stunde im Jahrhundert") == ["ein", "grund", "jede", "stunde", "im", "jahrhundert"])
    }

    @Test func englishNumberWordsMergeTensAndUnits() {
        #expect(STTScore.tokens("twenty one tickets, twenty-two, thirty and five") == ["21", "tickets", "22", "30", "and", "5"])
    }

    @Test func errorsCountSubstitutionsDeletionsInsertions() {
        #expect(STTScore.errors(expected: ["a", "b", "c"], heard: ["a", "b", "c"]) == 0)
        #expect(STTScore.errors(expected: ["a", "b", "c"], heard: ["a", "x", "c"]) == 1)
        #expect(STTScore.errors(expected: ["a", "b", "c"], heard: ["a", "c"]) == 1)
        #expect(STTScore.errors(expected: ["a", "b"], heard: ["a", "b", "c", "d"]) == 2)
        #expect(STTScore.errors(expected: ["a", "b"], heard: []) == 2)
        #expect(STTScore.errors(expected: [], heard: ["a"]) == 1)
    }

    @Test func werIsNormalized() {
        #expect(STTScore.wer(expected: "Öffne den Pull Request in SHOP-59.", heard: "öffne den pull request in shop neunundfünfzig") == 0)
        #expect(STTScore.wer(expected: "Mach das Licht aus", heard: "Mach das Licht an") == 0.25)
    }

    @Test func termsAreThoseInTheExpectedTextAndHitsNeedTheWholeSequence() {
        let terms = ["SHOP-59", "Ollama", "Pull Request", "herdr", "BILL"]
        #expect(STTScore.terms(terms, in: "Öffne den Pull-Request zu SHOP-59 in herdr") == ["SHOP-59", "Pull Request", "herdr"])
        #expect(STTScore.hit("SHOP-59", in: "shop neunundfünfzig"))
        #expect(STTScore.hit("Pull Request", in: "den Pull-Request"))
        #expect(!STTScore.hit("Pull Request", in: "den Pullrequest"))
        #expect(!STTScore.hit("herdr", in: "Herder"))
    }
}

struct STTReportTests {
    private func sample(_ name: String, _ expected: String, _ language: String = "de") -> STTSample {
        STTSample(name: name, audio: URL(fileURLWithPath: "/x/\(name).wav"), expected: expected, language: language)
    }

    @Test func resultScoresWordsAndTerms() {
        let r = STTResult(sample: sample("a", "Starte Ollama in herdr"), engine: "apple", heard: "Starte Olama in Herder", ms: 120,
                          terms: ["Ollama", "herdr", "MCP"])
        #expect(r.words == 4 && r.errors == 2 && r.wer == 0.5)
        #expect(r.terms == ["Ollama", "herdr"] && r.missed == ["Ollama", "herdr"])
    }

    @Test func summaryPoolsErrorsOverWordsAndCountsFailures() {
        let results = [
            STTResult(sample: sample("a", "eins zwei drei vier"), engine: "apple", heard: "1 2 3 4", ms: 100, terms: []),
            STTResult(sample: sample("b", "Mach das Licht aus"), engine: "apple", heard: "Mach Licht aus", ms: 300, terms: []),
            STTResult(sample: sample("en-c", "Turn off the light", "en"), engine: "apple", heard: "", error: "timeout", ms: 0, terms: []),
        ]
        let s = STTReport.summarize(results, engines: ["apple", "endpoint"])
        #expect(s.count == 1)
        #expect(s[0].wer == 5.0 / 12.0)
        #expect(s[0].werByLanguage == ["de": 1.0 / 8.0, "en": 1.0])
        #expect(s[0].failures == 1 && s[0].exact == 1 && s[0].medianMs == 100 && s[0].p90Ms == 300)
        let md = STTReport.markdown(results, engines: ["apple"], header: ["Proben: 3"])
        #expect(md.contains("| apple | 41.7 % | 12.5 % | 100.0 % | 1/3 | – | 100 ms | 300 ms | 1 |"))
        #expect(md.contains("Fehler: timeout"))
    }

    @Test func percentileUsesNearestRank() {
        #expect(STTReport.percentile([], 0.5) == 0)
        #expect(STTReport.percentile([5], 0.9) == 5)
        #expect(STTReport.percentile([1, 2, 3, 4, 5, 6, 7, 8, 9, 10], 0.5) == 5)
        #expect(STTReport.percentile([10, 1, 9, 2, 8, 3, 7, 4, 6, 5], 0.9) == 9)
    }
}

struct STTSamplesTests {
    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("stt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func loadsPairsLanguageAndWordsAndSkipsUncheckedOnes() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let wav = WAV.encode([0, 1, 2])
        for name in ["a", "en-b", "c", "d", "e"] { try wav.write(to: dir.appendingPathComponent(name + ".wav")) }
        try "Mach das Licht aus\n".write(to: dir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "# Kommentar\nTurn off\nthe light".write(to: dir.appendingPathComponent("en-b.txt"), atomically: true, encoding: .utf8)
        try "\(STTSampleRecorder.uncheckedMarker) – Vorschlag\nfoo".write(to: dir.appendingPathComponent("c.txt"), atomically: true, encoding: .utf8)
        try "\n".write(to: dir.appendingPathComponent("e.txt"), atomically: true, encoding: .utf8)
        try "Ollama\nOlama → Ollama\n".write(to: dir.appendingPathComponent("words.md"), atomically: true, encoding: .utf8)

        let set = try STTSampleSet.load(folder: dir)
        #expect(set.samples.map(\.name) == ["a", "en-b"])
        #expect(set.samples.map(\.language) == ["de", "en"])
        #expect(set.samples[1].expected == "Turn off the light")
        #expect(set.hasWords && set.words.terms == ["Ollama"])
        #expect(set.skipped.count == 3)
    }

    @Test func wavRoundTripsAndRejectsOtherFormats() throws {
        let samples: [Float] = [0, 0.5, -0.5, 1, -1]
        let decoded = try #require(WAV.decode(WAV.encode(WAV.pcm16(samples))))
        #expect(decoded.sampleRate == 16_000)
        #expect(zip(decoded.samples, samples).allSatisfy { abs($0 - $1) < 0.001 })
        // Stereo wird gemittelt.
        let stereo = try #require(WAV.decode(WAV.encode([16_383, -16_383, 32_767, 32_767], channels: 2)))
        #expect(stereo.samples.count == 2 && abs(stereo.samples[0]) < 0.001 && abs(stereo.samples[1] - 1) < 0.001)
        #expect(WAV.decode(Data("RIFF....WAVEjunk".utf8)) == nil)
        #expect(WAV.decode(Data()) == nil)
    }

    @Test func noiseIsDeterministicAndHitsTheRequestedDistance() {
        let speech = (0..<16_000).map { Float(sin(Double($0) * 0.05) * 0.3) }
        let a = STTNoise.mix(speech, snr: 20), b = STTNoise.mix(speech, snr: 20)
        #expect(a == b)
        let noise = zip(a, speech).map { Double($0 - $1) }
        let noisePower = noise.reduce(0) { $0 + $1 * $1 } / Double(noise.count)
        let speechPower = speech.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(speech.count)
        #expect(abs(10 * log10(speechPower / noisePower) - 20) < 0.5)
        #expect(STTNoise.mix([Float](repeating: 0, count: 100), snr: 20) == [Float](repeating: 0, count: 100))
    }

    @Test func recorderWritesWavAndUncheckedSuggestionWithoutOverwriting() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let recorder = STTSampleRecorder(folder: dir.appendingPathComponent("neu"))
        let speech = (0..<8_000).map { Float(sin(Double($0) * 0.05) * 0.3) }
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let first = try #require(recorder.save(samples: speech, suggestion: "Mach das Licht aus", engine: "apple", date: date))
        let second = try #require(recorder.save(samples: speech, suggestion: "noch mal", engine: "apple", date: date))
        #expect(second == first + "-2")
        #expect(recorder.save(samples: [Float](repeating: 0, count: 8_000), suggestion: "", engine: "apple") == nil)

        let set = try STTSampleSet.load(folder: recorder.folder)
        #expect(set.samples.isEmpty && set.skipped.count == 2) // erst nach dem Prüfen zählt eine Probe
        let txt = recorder.folder.appendingPathComponent(first + ".txt")
        #expect(try String(contentsOf: txt, encoding: .utf8).hasSuffix("\nMach das Licht aus\n"))
        try "Mach das Licht aus".write(to: txt, atomically: true, encoding: .utf8)
        #expect(try STTSampleSet.load(folder: recorder.folder).samples.map(\.name) == [first])
        #expect(STTSampleRecorder.fromEnvironment([:]) == nil)
        #expect(STTSampleRecorder.fromEnvironment(["LOTSE_STT_SAMPLES": "/tmp/x"])?.folder.path == "/tmp/x")
    }
}
