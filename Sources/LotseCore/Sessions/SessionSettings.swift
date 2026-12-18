import Foundation

/// Claude-Code-Sitzungen (`settings.json` → `sessions`, Design-Nachtrag Leitstelle). Alles bleibt auf dem Mac und wird nur
/// angezeigt; Antworten an Claude gibt nur der Nutzer. Darum keine Lockerung im bestätigten Stand.
public struct SessionSettings: Codable, Equatable, Sendable {
    /// Sitzungen beobachten (Liste von `claude agents` und Hooks). Früher `hooks`.
    public var enabled = true
    /// Pills über der Sprechtaste.
    public var pills = true

    public init() {}

    private enum CodingKeys: String, CodingKey { case enabled, pills }
    private enum LegacyKeys: String, CodingKey { case hooks }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let legacy = try? decoder.container(keyedBy: LegacyKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)).flatMap { $0 }
            ?? (try? legacy?.decodeIfPresent(Bool.self, forKey: .hooks)).flatMap { $0 } ?? true
        pills = (try? c.decodeIfPresent(Bool.self, forKey: .pills)).flatMap { $0 } ?? true
    }
}
