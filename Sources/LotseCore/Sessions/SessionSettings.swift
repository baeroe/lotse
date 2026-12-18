import Foundation

/// Claude-Code-Sitzungen (`settings.json` → `sessions`, Design-Nachtrag Leitstelle). Alles bleibt auf dem Mac und wird nur
/// angezeigt; Antworten an Claude gibt nur der Nutzer. Darum keine Lockerung im bestätigten Stand.
public struct SessionSettings: Codable, Equatable, Sendable {
    /// Sitzungen beobachten (Liste von `claude agents` und Hooks). Früher `hooks`.
    public var enabled = true
    /// Liste „Das musst du tun“ beim Halten der Sprechtaste. Früher `pills`.
    public var list = true
    /// Kürzel für das Panel mit Fokus (nil: aus). In der Datei `null` = aus, fehlt es, gilt ⌃⌥A.
    public var listKey: PushToTalkKey? = AttentionList.defaultKey

    public init() {}

    private enum CodingKeys: String, CodingKey { case enabled, list, listKey }
    private enum LegacyKeys: String, CodingKey { case hooks, pills }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let legacy = try? decoder.container(keyedBy: LegacyKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)).flatMap { $0 }
            ?? (try? legacy?.decodeIfPresent(Bool.self, forKey: .hooks)).flatMap { $0 } ?? true
        list = (try? c.decodeIfPresent(Bool.self, forKey: .list)).flatMap { $0 }
            ?? (try? legacy?.decodeIfPresent(Bool.self, forKey: .pills)).flatMap { $0 } ?? true
        if c.contains(.listKey) {
            let key = (try? c.decode(PushToTalkKey?.self, forKey: .listKey)).flatMap { $0 }
            listKey = key.flatMap { AttentionList.keyProblem($0) == nil ? $0 : AttentionList.defaultKey }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(list, forKey: .list)
        try c.encode(listKey, forKey: .listKey)  // nil als null: aus bleibt aus
    }
}
