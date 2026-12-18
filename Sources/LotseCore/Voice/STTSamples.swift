import Foundation
import os

/// Eine Probe für den Prüfstand der Spracherkennung: `<name>.wav` (16 kHz, 16 Bit) und `<name>.txt` (Sollwert).
public struct STTSample: Equatable, Sendable {
    public var name: String
    public var audio: URL
    public var expected: String
    /// Sprachcode (`de`, `en` …): aus dem Namen (`en-…`), sonst der Standard des Ordners.
    public var language: String
}

/// Ein Probenordner: alle `<name>.wav` mit `<name>.txt`, dazu optional `words.md` (eigene Wörter wie in der App, auch die
/// Fachbegriffe, deren Treffer gezählt werden). Zeilen mit `#` am Anfang zählen im Sollwert nicht; steht in der ersten Zeile
/// `# ungeprüft` (`STTSampleRecorder.uncheckedMarker`), ist es nur der Vorschlag der Aufnahme und die Probe wird übersprungen.
public struct STTSampleSet: Sendable {
    public var samples: [STTSample] = []
    public var words = WordList()
    public var hasWords = false
    /// Übersprungene Dateien mit Grund, für die Ausgabe.
    public var skipped: [String] = []

    public static func load(folder: URL, defaultLanguage: String = "de") throws -> STTSampleSet {
        let fm = FileManager.default
        var set = STTSampleSet()
        let names = try fm.contentsOfDirectory(atPath: folder.path).sorted()
        if let data = fm.contents(atPath: folder.appendingPathComponent("words.md").path) {
            set.words = WordList(data: data)
            set.hasWords = true
        }
        for file in names where file.lowercased().hasSuffix(".wav") {
            let name = String(file.dropLast(4))
            let txt = folder.appendingPathComponent(name + ".txt")
            guard let data = fm.contents(atPath: txt.path), let text = String(data: data, encoding: .utf8) else {
                set.skipped.append("\(file): kein \(name).txt")
                continue
            }
            let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            if lines.first?.hasPrefix(STTSampleRecorder.uncheckedMarker) == true {
                set.skipped.append("\(file): ungeprüft (erste Zeile \(STTSampleRecorder.uncheckedMarker))")
                continue
            }
            let expected = lines.filter { !$0.isEmpty && !$0.hasPrefix("#") }.joined(separator: " ")
            guard !expected.isEmpty else {
                set.skipped.append("\(file): \(name).txt ist leer")
                continue
            }
            set.samples.append(STTSample(name: name, audio: folder.appendingPathComponent(file), expected: expected,
                                         language: language(of: name) ?? defaultLanguage))
        }
        return set
    }

    /// `en-licht` → `en` (Sprachcodes der App), sonst nil.
    static func language(of name: String) -> String? {
        guard let dash = name.firstIndex(of: "-") else { return nil }
        let code = String(name[..<dash]).lowercased()
        return AppLanguage(rawValue: code)?.rawValue
    }
}

/// Leichtes Raumrauschen für den Prüfstand (`--noise <dB>`): tiefpassgefiltertes Rauschen aus festem Startwert, also bei
/// jedem Lauf gleich, im Abstand `snr` dB unter der Sprache (Leistung der Fenster über der Stille-Schwelle).
public enum STTNoise {
    public static func mix(_ samples: [Float], snr: Double, seed: UInt64 = 0x4C6F_7473_6531) -> [Float] {
        guard !samples.isEmpty else { return samples }
        let window = WAV.sampleRate / 10
        var power = 0.0, count = 0
        var start = 0
        while start < samples.count {
            let end = min(samples.count, start + window)
            let rms = samples[start..<end].withUnsafeBufferPointer { AudioLevel.rms($0) }
            if rms >= VoiceClient.silenceRMS {
                power += samples[start..<end].reduce(0.0) { $0 + Double($1) * Double($1) }
                count += end - start
            }
            start = end
        }
        guard count > 0 else { return samples }
        let target = (power / Double(count)) / pow(10, snr / 10)

        var state = seed, low = 0.0
        var noise = [Double](repeating: 0, count: samples.count)
        for i in noise.indices {
            // SplitMix64, gleichverteilt in −1…1; einpoliger Tiefpass macht daraus ein dumpfes Rauschen wie Lüfter oder Raum.
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            z ^= z >> 31
            let white = Double(z >> 11) / Double(1 << 53) * 2 - 1
            low = 0.9 * low + 0.1 * white
            noise[i] = low
        }
        let noisePower = noise.reduce(0) { $0 + $1 * $1 } / Double(noise.count)
        let gain = noisePower > 0 ? (target / noisePower).squareRoot() : 0
        return zip(samples, noise).map { s, n in min(1, max(-1, s + Float(n * gain))) }
    }
}

/// Speichert Aufnahmen der Sprechtaste als Proben (`LOTSE_STT_SAMPLES=<ordner>`): `<zeit>.wav` (16 kHz mono) und `<zeit>.txt`
/// mit der Erkennung als Vorschlag für den Sollwert, erste Zeile `# ungeprüft`. Erst wenn der Nutzer den Text geprüft und die
/// Zeile gelöscht hat, zählt die Probe im Prüfstand. Stille Aufnahmen werden nicht gespeichert.
public struct STTSampleRecorder: Sendable {
    public static let environmentKey = "LOTSE_STT_SAMPLES"
    public static let uncheckedMarker = "# ungeprüft"
    public let folder: URL
    private let log = Logger(subsystem: "dev.hauss.lotse", category: "speech")

    public init(folder: URL) { self.folder = folder }

    /// Aus der Umgebung; nil ohne Variable (der Normalfall).
    public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> STTSampleRecorder? {
        guard let path = env[environmentKey], !path.isEmpty else { return nil }
        return STTSampleRecorder(folder: URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true))
    }

    /// Schreibt die Probe; liefert den Namen ohne Endung (nil bei Stille oder Fehler, der Fehler steht im Log).
    @discardableResult
    public func save(samples: [Float], suggestion: String, engine: String, date: Date = Date()) -> String? {
        guard !samples.isEmpty, !VoiceClient.isSilent(samples) else { return nil }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyyMMdd-HHmmss"
            let base = "rec-" + f.string(from: date)
            var name = base, n = 2
            while fm.fileExists(atPath: folder.appendingPathComponent(name + ".wav").path) { name = "\(base)-\(n)"; n += 1 }
            let text = "\(Self.uncheckedMarker) – Vorschlag von \(engine); korrigieren, dann diese Zeile löschen\n\(suggestion)\n"
            // Ohne Überschreiben: gibt es die Datei inzwischen doch, scheitert das Schreiben.
            try WAV.encode(WAV.pcm16(samples)).write(to: folder.appendingPathComponent(name + ".wav"), options: .withoutOverwriting)
            try Data(text.utf8).write(to: folder.appendingPathComponent(name + ".txt"), options: .withoutOverwriting)
            log.info("Probe gespeichert: \(name, privacy: .public)")
            return name
        } catch {
            log.error("Probe nicht gespeichert: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
