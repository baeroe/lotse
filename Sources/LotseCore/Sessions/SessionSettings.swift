import Foundation

/// Agenten-Sitzungen (`settings.json` → `sessions`, Design-Nachtrag Sitzungen). Alles bleibt auf dem Mac und wird nur angezeigt,
/// darum keine Lockerung im bestätigten Stand. herdr schaltet `notices.herdr.enabled`.
public struct SessionSettings: Codable, Equatable, Sendable {
    /// Laufende `claude`/`codex`/`pi`-Prozesse erkennen (alle 30 s).
    public var processes = true
    /// Meldungen von Hooks (`Lotse session`) annehmen.
    public var hooks = true
    /// Pills über der Sprechtaste.
    public var pills = true

    public init() {}

    private enum CodingKeys: String, CodingKey { case processes, hooks, pills }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        processes = (try? c.decodeIfPresent(Bool.self, forKey: .processes)).flatMap { $0 } ?? true
        hooks = (try? c.decodeIfPresent(Bool.self, forKey: .hooks)).flatMap { $0 } ?? true
        pills = (try? c.decodeIfPresent(Bool.self, forKey: .pills)).flatMap { $0 } ?? true
    }
}
