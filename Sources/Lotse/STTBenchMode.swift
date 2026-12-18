import Foundation
import LotseCore
import LotseMac

/// Prüfstand der Spracherkennung (`make stt-bench`, docs/voice.md): dieselben Proben durch Apple (SpeechAnalyzer, Datei) und einen
/// OpenAI-kompatiblen Endpunkt, je mit und ohne eigene Wörter. Ohne App, Fenster und Mikrofon; Ausgabe deutsch.
///
///     Lotse --stt-bench <proben> [--out build/stt-bench] [--url <basis>] [--model whisper-1] [--noise <dB>] [--engines "apple endpoint"]
enum STTBenchMode {
    struct Options: Equatable {
        var samples = ""
        var out = "build/stt-bench"
        var url = ""
        var model = "whisper-1"
        var noise: Double?
        var engines = ["apple", "endpoint"]
    }

    static func isCommand(_ arguments: [String]) -> Bool { arguments.dropFirst().first == "--stt-bench" }

    static func parse(_ args: [String]) throws -> Options {
        var o = Options(), i = 0
        func value() throws -> String {
            i += 1
            guard i < args.count else { throw failure("\(args[i - 1]) braucht einen Wert") }
            return args[i]
        }
        while i < args.count {
            switch args[i] {
            case "--out": o.out = try value()
            case "--url": o.url = try value()
            case "--model": o.model = try value()
            case "--noise":
                guard let db = Double(try value()) else { throw failure("--noise: Abstand in dB, z. B. 20") }
                o.noise = db
            case "--engines": o.engines = try value().split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
            default:
                guard o.samples.isEmpty, !args[i].hasPrefix("--") else { throw failure("Unbekannte Option \(args[i])") }
                o.samples = args[i]
            }
            i += 1
        }
        guard !o.samples.isEmpty else { throw failure("Probenordner fehlt") }
        return o
    }

    static func run(_ arguments: [String]) -> Never {
        Task { @MainActor in
            do {
                try await measure(parse(Array(arguments.dropFirst(2))))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("stt-bench: \(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
        dispatchMain()
    }

    private struct Engine {
        let name: String
        let apple: Bool
        let words: Bool
    }

    private static func measure(_ o: Options) async throws {
        let folder = URL(fileURLWithPath: o.samples, isDirectory: true)
        let set = try STTSampleSet.load(folder: folder)
        guard !set.samples.isEmpty else { throw failure("Keine Proben in \(o.samples) (\(set.skipped.count) übersprungen)") }
        let stt = VoiceSettings.STT(engine: .openAICompatible, url: o.url, model: o.model)
        var engines: [Engine] = []
        for e in o.engines {
            switch e {
            case "apple": engines.append(Engine(name: "apple", apple: true, words: false))
            case "endpoint":
                guard VoiceEndpoint.url(o.url, path: VoiceEndpoint.transcriptionsPath) != nil else {
                    emit("Endpunkt übersprungen: keine gültige --url (STT_URL)")
                    continue
                }
                engines.append(Engine(name: "endpoint", apple: false, words: false))
            default: throw failure("--engines: apple, endpoint")
            }
            if set.hasWords, !set.words.isEmpty, let last = engines.last, last.name == e {
                engines.append(Engine(name: e + "+wörter", apple: last.apple, words: true))
            }
        }
        guard !engines.isEmpty else { throw failure("Keine Engine zu messen") }

        let run = try outputFolder(o.out)
        let temp = run.appendingPathComponent("audio", isDirectory: true)
        let speech = SpeechEngine()
        let client = VoiceClient(key: { ProcessInfo.processInfo.environment[$0] })

        // Audio einmal vorbereiten: mit Rauschen als eigene Datei (Apple liest Dateien), sonst das Original.
        var audio: [String: (file: URL, wav: Data)] = [:]
        for s in set.samples {
            let data = try Data(contentsOf: s.audio)
            guard let decoded = WAV.decode(data), decoded.sampleRate == WAV.sampleRate else {
                throw failure("\(s.audio.lastPathComponent): nur WAV mit 16 kHz und 16 Bit")
            }
            guard let db = o.noise else { audio[s.name] = (s.audio, data); continue }
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
            let noisy = WAV.encode(WAV.pcm16(STTNoise.mix(decoded.samples, snr: db)))
            let file = temp.appendingPathComponent(s.name + ".wav")
            try noisy.write(to: file)
            audio[s.name] = (file, noisy)
        }

        func transcribe(_ s: STTSample, _ e: Engine) async -> (text: String, error: String?, ms: Int) {
            let start = ContinuousClock.now
            let terms = e.words ? set.words.terms : []
            do {
                let raw: String
                if e.apple {
                    raw = try await speech.transcribe(file: audio[s.name]!.file, locale: (AppLanguage(rawValue: s.language) ?? .de).speechLocale(),
                                                      terms: terms)
                } else {
                    raw = try await client.transcribe(wav: audio[s.name]!.wav, settings: stt, language: s.language, prompt: WordList.prompt(terms))
                }
                let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
                return (e.words ? set.words.apply(to: raw) : raw, nil, ms)
            } catch {
                return ("", String(describing: error), Int((ContinuousClock.now - start) / .milliseconds(1)))
            }
        }

        // Aufwärmen (zählt nicht): Apple lädt das Sprachmodell je Sprache, der Server sein Modell.
        emit("Aufwärmen …")
        for language in Set(set.samples.map(\.language)).sorted() {
            guard let s = set.samples.first(where: { $0.language == language }) else { continue }
            for e in engines where !e.words { _ = await transcribe(s, e) }
        }

        var results: [STTResult] = []
        for (n, s) in set.samples.enumerated() {
            for e in engines {
                let r = await transcribe(s, e)
                let result = STTResult(sample: s, engine: e.name, heard: r.text, error: r.error, ms: r.ms, terms: set.words.terms)
                results.append(result)
                emit(String(format: "[%2d/%d] ", n + 1, set.samples.count) + s.name.padding(toLength: 26, withPad: " ", startingAt: 0)
                     + e.name.padding(toLength: 16, withPad: " ", startingAt: 0)
                     + String(format: "%5d ms  WER %5.1f %%  ", r.ms, result.wer * 100) + (r.error.map { "Fehler: \($0)" } ?? r.text).replacingOccurrences(of: "\n", with: " "))
            }
        }

        let languages = Dictionary(grouping: set.samples, by: \.language).map { "\($0.value.count) \($0.key)" }.sorted().joined(separator: ", ")
        var header = [
            "Lauf: \(run.lastPathComponent), Proben: \(set.samples.count) (\(languages)) aus `\(o.samples)`",
            "Rauschen: " + (o.noise.map { "\(Int($0)) dB Abstand (tiefpassgefiltert, fester Startwert)" } ?? "keins"),
            "apple: SpeechAnalyzer/SpeechTranscriber (progressiveTranscription, wie in der App), Datei ganz analysiert; Sprache aus dem Namen (`en-…`), sonst de",
        ]
        if engines.contains(where: { !$0.apple }) {
            header.append("endpoint: \(VoiceEndpoint.host(o.url)), Modell `\(o.model)`, `language` und `prompt` wie in der App; Zeit = Upload bis Antwort")
        }
        if set.hasWords {
            header.append("+wörter: words.md des Ordners, \(set.words.terms.count) Begriffe als Hinweis (Apple: contextualStrings, Endpunkt: prompt), \(set.words.replacements.count) Ersetzungen danach")
        }
        header.append("Je Sprache und Engine ein Aufwärm-Durchgang vorab, nicht gezählt")
        if !set.skipped.isEmpty { header.append("Übersprungen: " + set.skipped.joined(separator: "; ")) }
        let names = engines.map(\.name)
        let summary = STTReport.markdown(results, engines: names, header: header)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let json = try encoder.encode(["results": results])
        try json.write(to: run.appendingPathComponent("results.json"))
        try Data(summary.utf8).write(to: run.appendingPathComponent("summary.md"))
        try? FileManager.default.removeItem(at: temp)
        emit("\n" + summary)
        emit("Ergebnis: \(run.path)")
    }

    /// `build/stt-bench/<JJJJ-MM-TT-HHMM>`, bei Kollision mit `-2` usw.
    private static func outputFolder(_ base: String) throws -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmm"
        let root = URL(fileURLWithPath: base, isDirectory: true), stamp = f.string(from: Date())
        var url = root.appendingPathComponent(stamp, isDirectory: true), n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = root.appendingPathComponent("\(stamp)-\(n)", isDirectory: true)
            n += 1
        }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Ausgabe für den Nutzer im Terminal (kein Log).
    private static func emit(_ line: String) { FileHandle.standardOutput.write(Data((line + "\n").utf8)) }

    private static func failure(_ text: String) -> NSError {
        NSError(domain: "dev.hauss.lotse.stt-bench", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
    }
}
