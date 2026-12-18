import Foundation

/// Meldungen (`settings.json` → `notices`, Design-Nachtrag Meldungen). Agenten und `Lotse notify` sind an (beides bleibt auf dem
/// Mac), ntfy ist aus; ein von außen gesetzter ntfy-Feed wartet auf Bestätigung wie ein Sprach-Endpunkt (`ApprovalRules`).
public struct NoticeSettings: Codable, Equatable, Sendable {
    /// Meldungen zu Agenten-Sitzungen (Design-Nachtrag Leitstelle). Früher `herdr` mit `blocked`/`done`; ein alter Eintrag wird gelesen.
    public struct Agents: Codable, Equatable, Sendable {
        /// Agent wartet auf dich (Freigabe, Frage): dringend.
        public var waiting = true
        /// Agent ist fertig.
        public var done = true
        public init(waiting: Bool = true, done: Bool = true) { self.waiting = waiting; self.done = done }
    }

    public struct Notify: Codable, Equatable, Sendable {
        public var enabled = true
        public init() {}
    }

    public struct Ntfy: Codable, Equatable, Sendable {
        public var enabled = false
        /// Basisadresse, z. B. `https://ntfy.sh`; https, http nur im eigenen Netz.
        public var server = ""
        public var topic = ""
        public init(enabled: Bool = false, server: String = "", topic: String = "") {
            self.enabled = enabled; self.server = server; self.topic = topic
        }

        /// Wohin Lotse verbindet, wenn eingeschaltet; nil, wenn aus oder ungültig.
        public var target: String? { enabled ? NtfyFeed.target(server: server, topic: topic) : nil }
    }

    public var agents = Agents()
    public var notify = Notify()
    public var ntfy = Ntfy()
    /// Leiseres fällt weg (1–5 wie ntfy).
    public var minPriority = 1
    /// Ton aus `/System/Library/Sounds` (ohne Endung), leer = kein Ton.
    public var sound = "Glass"
    public var urgentSound = "Hero"
    /// Titel und Text vorlesen (mit der Stimme aus „Stimme“).
    public var speak = false

    public init() {}

    private enum CodingKeys: String, CodingKey { case agents, notify, ntfy, minPriority, sound, urgentSound, speak }
    private enum LegacyKeys: String, CodingKey { case herdr }
    private enum HerdrKeys: String, CodingKey { case blocked, done }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = NoticeSettings()
        if let a = (try? c.decodeIfPresent(Agents.self, forKey: .agents)).flatMap({ $0 }) {
            agents = a
        } else if let old = try? decoder.container(keyedBy: LegacyKeys.self).nestedContainer(keyedBy: HerdrKeys.self, forKey: .herdr) {
            // Bis 2026-12-18: `notices.herdr.blocked`/`done` galten schon für alle Agenten.
            agents = Agents(waiting: (try? old.decodeIfPresent(Bool.self, forKey: .blocked)).flatMap { $0 } ?? true,
                            done: (try? old.decodeIfPresent(Bool.self, forKey: .done)).flatMap { $0 } ?? true)
        } else {
            agents = d.agents
        }
        notify = (try? c.decodeIfPresent(Notify.self, forKey: .notify)).flatMap { $0 } ?? d.notify
        ntfy = try c.decodeIfPresent(Ntfy.self, forKey: .ntfy) ?? d.ntfy
        minPriority = min(5, max(1, (try? c.decodeIfPresent(Int.self, forKey: .minPriority)).flatMap { $0 } ?? d.minPriority))
        sound = Self.soundName((try? c.decodeIfPresent(String.self, forKey: .sound)).flatMap { $0 } ?? d.sound)
        urgentSound = Self.soundName((try? c.decodeIfPresent(String.self, forKey: .urgentSound)).flatMap { $0 } ?? d.urgentSound)
        speak = (try? c.decodeIfPresent(Bool.self, forKey: .speak)).flatMap { $0 } ?? d.speak
    }

    /// Nur ein schlichter Name (kein Pfad): Buchstaben, Ziffern, Leerzeichen, `-`, `_`, höchstens 40 Zeichen; sonst leer.
    public static func soundName(_ raw: String) -> String {
        raw.wholeMatch(of: /[A-Za-z0-9 _\-]{0,40}/) != nil ? raw : ""
    }
}

extension NoticeSettings.Agents {
    private enum CodingKeys: String, CodingKey { case waiting, done }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        waiting = try c.decodeIfPresent(Bool.self, forKey: .waiting) ?? true
        done = try c.decodeIfPresent(Bool.self, forKey: .done) ?? true
    }
}

extension NoticeSettings.Ntfy {
    private enum CodingKeys: String, CodingKey { case enabled, server, topic }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        server = try c.decodeIfPresent(String.self, forKey: .server) ?? ""
        topic = try c.decodeIfPresent(String.self, forKey: .topic) ?? ""
    }
}

/// Ein von außen eingeschalteter oder geänderter ntfy-Feed, der auf Bestätigung wartet: Lotse verbände sich dann mit diesem
/// Server und schickte ihm den Token `LOTSE_NTFY_TOKEN`.
public struct NoticeFeedChange: Equatable, Sendable {
    public let host: String
    public let topic: String
    public let plainHTTP: Bool

    public init(_ ntfy: NoticeSettings.Ntfy) {
        host = VoiceEndpoint.host(ntfy.server)
        topic = ntfy.topic
        plainHTTP = VoiceEndpoint.base(ntfy.server)?.scheme?.lowercased() == "http"
    }
}

extension Settings {
    /// ntfy-Feed, den `self` gegenüber `old` einschaltet oder auf einen anderen Server/Topic setzt. Ausschalten lockert nichts.
    public func newNoticeFeed(from old: Settings) -> NoticeFeedChange? {
        guard let t = notices.ntfy.target, t != old.notices.ntfy.target else { return nil }
        return NoticeFeedChange(notices.ntfy)
    }
}
