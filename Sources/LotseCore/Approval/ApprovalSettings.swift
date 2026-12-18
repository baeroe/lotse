import Foundation

/// Wie Lotse vor Aktionen fragt (Freiheit-Design A3: drei Modi statt „Normal“/„Ohne Rückfragen“ mit Kategorien). Bleibt bis
/// zum Umstellen (settings.json, `approvals.level`).
public enum ApprovalLevel: String, Codable, CaseIterable, Sendable {
    /// Jede Aktion mit Wirkung fragt.
    case askAll = "ask"
    /// Harte Regeln, dann der Prüfer (Standard).
    case auto
    /// Alles wird nur angekündigt; nur die Sperrliste gilt.
    case bypass

    /// Gespeicherter Wert, auch aus älteren Versionen: `normal` wird „Auto“, `noQuestions` und das frühere `unrestricted`
    /// werden „Bypass“ (Migration, Freiheit-Design A3).
    public static func parse(_ raw: String) -> ApprovalLevel? {
        switch raw {
        case "normal": .auto
        case "noQuestions", "unrestricted": .bypass
        default: ApprovalLevel(rawValue: raw)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let raw = try c.decode(String.self)
        guard let level = Self.parse(raw) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unbekannter Modus „\(raw)“")
        }
        self = level
    }

    public var title: String {
        switch self {
        case .askAll: L("Alles fragen")
        case .auto: L("Auto")
        case .bypass: L("Bypass")
        }
    }

    /// Ein Satz für Reiter und Menü.
    public var detail: String {
        switch self {
        case .askAll: L("Lotse fragt vor jeder Aktion mit Wirkung.")
        case .auto: L("Harmloses läuft ohne Rückfrage, ein Prüfer schaut vorher drauf. Nach Fremdinhalt fragt Lotse bei allem, was nach draußen geht.")
        case .bypass: L("Alles wird nur angekündigt, ohne Prüfer. Geheimnisse wie SSH-Schlüssel bleiben gesperrt.")
        }
    }
}

/// Modus und Prüfer-Modell, gespeichert unter `approvals` in settings.json. Fehlendes gilt als „Auto“ mit dem Hauptmodell als
/// Prüfer. Die früheren Kategorien (`categories`) werden beim Laden übergangen und nicht mehr geschrieben.
public struct ApprovalSettings: Codable, Equatable, Sendable {
    public var level = ApprovalLevel.auto
    /// Modell des Prüfers in „Auto“ (nur Ollama: ein eigenes Cloud-Modell nur für den Prüfer gibt es nicht); nil = das
    /// Hauptmodell (immer ohne Nachdenken).
    public var judge: ModelSelection?

    public init(level: ApprovalLevel = .auto, judge: ModelSelection? = nil) {
        self.level = level
        self.judge = judge
    }

    private enum CodingKeys: String, CodingKey { case level, judge }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        level = try c.decodeIfPresent(ApprovalLevel.self, forKey: .level) ?? .auto
        // Leere ID, fehlender oder anderer Anbieter als Ollama: wie das Hauptmodell.
        let raw = try c.decodeIfPresent([String: String].self, forKey: .judge)
        if let id = raw?["id"], !id.isEmpty, (raw?["provider"] ?? ModelProvider.ollama.rawValue) == ModelProvider.ollama.rawValue {
            judge = .ollama(id)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(level, forKey: .level)
        try c.encodeIfPresent(judge, forKey: .judge)
    }
}
