import Foundation

public actor SettingsStore {
    private let fileURL: URL
    public private(set) var current = Settings()
    public private(set) var lastError: String?

    public init(fileURL: URL) { self.fileURL = fileURL }

    /// Sprache aus der Datei, ohne sie anzulegen (für die Oberfläche beim Start); fehlt sie oder ist sie kaputt, die
    /// Systemsprache wie bei `Settings()`.
    public nonisolated static func language(at url: URL) -> AppLanguage {
        guard let data = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(Settings.self, from: data) else {
            return AppLanguage.preferred()
        }
        return s.appLanguage
    }

    /// Reads the file; creates folder and file with defaults if missing. On errors the last good state stays.
    @discardableResult
    public func load() -> Settings {
        let fm = FileManager.default
        if !fm.fileExists(atPath: fileURL.path) {
            do { try write(Settings()) } catch { lastError = "\(error)"; return current }
        }
        do {
            current = try Settings.decode(Data(contentsOf: fileURL))
            lastError = nil
        } catch {
            lastError = "\(error)"
        }
        return current
    }

    /// Zuletzt selbst geschrieben; der Reload des ConfigWatchers danach ist kein Eingriff von außen.
    private var lastWritten: Settings?


    /// Für den ConfigWatcher: liest die Datei und sagt im selben Aufruf, ob sie den eigenen letzten Schreibvorgang enthält
    /// (Wertvergleich, Schreibweise egal). Dann ist es kein Eingriff von außen.
    public func reload() -> (settings: Settings, ownWrite: Bool) {
        let s = load()
        return (s, s == lastWritten)
    }

    public func save(_ settings: Settings) throws {
        try settings.validate()
        try write(settings)
        current = settings
        lastError = nil
    }

    private func write(_ settings: Settings) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try enc.encode(settings).write(to: fileURL, options: .atomic)
        lastWritten = settings
    }
}
