import Foundation

/// Lotses Verzeichnis für alles, was der Nutzer pflegt (Toolkit-Design, „Verzeichnis ~/.lotse“): `~/.lotse`, überschreibbar
/// per Umgebungsvariable `LOTSE_HOME` (Tests, Prüfstand, mehrere Profile). Laufzeitdaten (Verlauf, Protokoll) liegen nicht hier.
public struct LotseHome: Equatable, Sendable {
    public static let environmentKey = "LOTSE_HOME"

    public let root: URL

    public init(root: URL) { self.root = root.standardizedFileURL }

    /// `LOTSE_HOME` (mit `~` am Anfang aufgelöst, relativ zum Arbeitsordner), sonst `<home>/.lotse`.
    public static func resolve(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> LotseHome {
        if let raw = environment[environmentKey]?.trimmingCharacters(in: .whitespaces), !raw.isEmpty {
            if raw == "~" { return LotseHome(root: home) }
            if raw.hasPrefix("~/") { return LotseHome(root: home.appendingPathComponent(String(raw.dropFirst(2)), isDirectory: true)) }
            return LotseHome(root: URL(fileURLWithPath: raw, isDirectory: true))
        }
        return LotseHome(root: home.appendingPathComponent(".lotse", isDirectory: true))
    }

    /// Das Verzeichnis dieses Prozesses.
    public static var current: LotseHome { resolve() }

    /// Bis V2 Aufgabe 5 lag alles in `~/.config/lotse`; nur der Umzug liest dort noch.
    public static func legacyDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".config/lotse", isDirectory: true)
    }

    public var settingsFile: URL { root.appendingPathComponent("settings.json") }
    public var mcpFile: URL { root.appendingPathComponent("mcp.json") }
    public var instructionsFile: URL { root.appendingPathComponent("instructions.md") }
    public var memoryFile: URL { root.appendingPathComponent("memory.md") }
    public var wordsFile: URL { root.appendingPathComponent(WordsSource.fileName) }
    public var skillsDirectory: URL { root.appendingPathComponent("skills", isDirectory: true) }
    public var toolsDirectory: URL { root.appendingPathComponent("tools", isDirectory: true) }
    /// Von Lotse geschrieben, nicht zum Pflegen: bestätigter Stand und seine Kopien.
    public var stateDirectory: URL { root.appendingPathComponent("state", isDirectory: true) }
    public var approvedFile: URL { stateDirectory.appendingPathComponent("approved.json") }
    public var approvedCopies: URL { stateDirectory.appendingPathComponent("approved", isDirectory: true) }
}
