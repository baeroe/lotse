import Foundation

/// Woher das Modell kommt: Ollama auf dem Mac (Standard) oder ein Cloud-Anbieter, nur mit API-Schlüssel und nur per Opt-in
/// (Cloud-Nachtrag im Toolkit-Design, 2026-12-17).
public enum ModelProvider: String, Codable, CaseIterable, Sendable {
    case ollama, anthropic, openai, google

    public var isCloud: Bool { self != .ollama }

    /// Konto im Schlüsselbund (Dienst `dev.hauss.lotse`) bzw. Umgebungsvariable beim Prüfstand.
    public var keyName: String? {
        switch self {
        case .ollama: nil
        case .anthropic: "ANTHROPIC_API_KEY"
        case .openai: "OPENAI_API_KEY"
        case .google: "GEMINI_API_KEY"
        }
    }

    /// Eigenname, nicht übersetzt.
    public var displayName: String {
        switch self {
        case .ollama: "Ollama"
        case .anthropic: "Anthropic"
        case .openai: "OpenAI"
        case .google: "Google"
        }
    }

    /// Bekannte Modelle, das erste ist der Vorschlag beim Umschalten (Stand 2026-12-17; Quellen in `docs/models.md`).
    /// Ollama: was installiert ist.
    public var knownModels: [String] {
        switch self {
        case .ollama: []
        case .anthropic: ["claude-haiku-5-5", "claude-sonnet-5-5", "claude-opus-5-5", "claude-fable-5-2"]
        case .openai: ["gpt-6.2-sol", "gpt-6.3-astra", "gpt-6.1-terra", "gpt-6-luna"]
        case .google: ["gemini-4-hydrogen", "gemini-4-neon", "gemini-4-carbon"]
        }
    }
}

/// Das Hauptmodell: Anbieter und Modell-ID (`settings.json`: `"model": {"provider": "anthropic", "id": "claude-haiku-5-5"}`).
/// Als eine Zeichenkette (`qualified`, `ChatRequest.model`, Prüfstand `MODELS=`): Ollama-Modelle ohne Präfix wie bisher, Cloud
/// mit `<anbieter>/<id>`; `ModelRouter` trennt das wieder.
public struct ModelSelection: Codable, Equatable, Hashable, Sendable {
    public var provider: ModelProvider
    public var id: String

    public init(provider: ModelProvider, id: String) {
        self.provider = provider
        self.id = id
    }

    public static func ollama(_ id: String) -> ModelSelection { ModelSelection(provider: .ollama, id: id) }

    public var qualified: String { provider == .ollama ? id : "\(provider.rawValue)/\(id)" }

    /// `anthropic/claude-haiku-5-5` → Anthropic; alles ohne bekannten Präfix ist ein Ollama-Tag (auch `hf.co/…`).
    public static func parse(_ s: String) -> ModelSelection {
        if let slash = s.firstIndex(of: "/"), let p = ModelProvider(rawValue: String(s[..<slash])), p.isCloud {
            return ModelSelection(provider: p, id: String(s[s.index(after: slash)...]))
        }
        return .ollama(s)
    }

    /// Cloud-Modell-IDs: Buchstaben, Ziffern, `.`, `-`, `_`, `:`; höchstens 100 Zeichen (geht nur in den JSON-Body).
    public static func isValidCloudID(_ id: String) -> Bool {
        id.count <= 100 && id.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._:\-]*/) != nil
    }

    private enum CodingKeys: String, CodingKey { case provider, id }

    /// Ein unbekannter Anbieter gilt als Ollama mit dem Standardmodell (strenger, nichts geht hinaus).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try c.decodeIfPresent(String.self, forKey: .provider) ?? ModelProvider.ollama.rawValue
        let id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        guard let p = ModelProvider(rawValue: raw) else {
            self = .ollama(Settings.defaultMainModel)
            return
        }
        self.init(provider: p, id: id.isEmpty ? (p == .ollama ? Settings.defaultMainModel : p.knownModels[0]) : id)
    }
}
