import Foundation

/// Agenten-Sitzungen (`settings.json` → `sessions`, Design-Nachtrag Leitstelle). Alles bleibt auf dem Mac und wird nur angezeigt,
/// darum keine Lockerung im bestätigten Stand.
public struct SessionSettings: Codable, Equatable, Sendable {
    /// Meldungen von Hooks (`Lotse session`) annehmen.
    public var hooks = true
    /// Pills über der Sprechtaste.
    public var pills = true

    public init() {}

    private enum CodingKeys: String, CodingKey { case hooks, pills }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hooks = (try? c.decodeIfPresent(Bool.self, forKey: .hooks)).flatMap { $0 } ?? true
        pills = (try? c.decodeIfPresent(Bool.self, forKey: .pills)).flatMap { $0 } ?? true
    }
}
