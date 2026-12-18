import Foundation

public enum ModelRole: String, Codable, CaseIterable, Sendable { case main }

public enum SettingsError: Error, Equatable { case ollamaNotLoopback(String), invalid(String) }

/// Laufzeitdaten außerhalb von `LotseHome` (Toolkit-Design: Verlauf, Protokoll, Logs bleiben, wo sie sind).
public enum LotsePaths {
    /// Durchgehender Verlauf (Gedächtnis/Verlauf-Design, Abschnitt 4).
    public static var historyFile: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Lotse/history.jsonl")
    }
    public static var logDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Lotse", isDirectory: true)
    }
    /// Arbeitsordner für Screenshots und die Shell (`Scratchpad`, Freiheit-Design B1).
    public static var scratchDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/dev.hauss.lotse/scratch", isDirectory: true)
    }
}

public struct Settings: Codable, Equatable, Sendable {
    public static let defaultMainModel = "qwen4-128k"

    /// Hauptmodell: Anbieter und ID (`"model": {"provider": "ollama", "id": "qwen4-128k"}`). Standard Ollama; ein Cloud-Modell
    /// gilt nur bestätigt (`ApprovalRules`, wie ein Sprach-Endpunkt). Alte Dateien mit `models.main` laden als Ollama-Modell.
    public var model = ModelSelection.ollama(Settings.defaultMainModel)
    public var ollamaURL = URL(string: "http://127.0.0.1:11434")!
    public var think = "low"
    public var keepAlive = "30m"
    public var pushToTalkKey = PushToTalkKey.rightOption
    /// Sprache für Oberfläche, Spracherkennung, Antwort und Stimme: `de`, `en`, `fr`, `it` oder `es` (`AppLanguage`). Standard ist
    /// die Systemsprache, falls unterstützt, sonst Englisch. Ältere Werte wie „de-DE“ werden zu „de“.
    public var language = AppLanguage.preferred().rawValue
    public var announceMs = 500
    public var maxSteps = 25
    public var trace = true
    /// Modus (Alles fragen, Auto, Bypass) und Prüfer-Modell.
    public var approvals = ApprovalSettings()
    /// Eingeschaltete Skills (Ordnernamen unter `~/.lotse/skills`), Standard keine (Sprachassistent-Design, Skills).
    public var skills: [String] = []
    /// Abgeschaltete eigene Tools (Ordnernamen unter `~/.lotse/tools`). Standard: jedes bestätigte Tool ist an. Ein neues
    /// Tool muss man ohnehin erst bestätigen; ein zweiter Schalter „einschalten“ wäre dieselbe Entscheidung noch einmal.
    /// Abschalten gilt sofort, Einschalten von außen (Name hier entfernt) erst nach Bestätigung.
    public var disabledTools: [String] = []
    /// Werkzeug `shell` (Freiheit-Design B2): Standard aus; von außen eingeschaltet erst nach Bestätigung, aus gilt sofort.
    public var shell = false
    /// Spracherkennung und Vorlesen (V2 Aufgabe 8). Ein von außen gesetzter Endpunkt wartet auf Bestätigung (`ApprovalRules`).
    public var voice = VoiceSettings()
    /// Meldungen zu Agenten, von `Lotse notify` und ntfy; ein von außen gesetzter ntfy-Feed wartet auf Bestätigung.
    public var notices = NoticeSettings()
    /// Agenten-Sitzungen: Prozesse erkennen, Hooks annehmen, Pills (Design-Nachtrag Sitzungen).
    public var sessions = SessionSettings()

    public init() {}

    /// Das Modell als eine Zeichenkette für `ChatRequest.model`: Ollama-Name wie bisher, Cloud `<anbieter>/<id>` (`ModelRouter`).
    public func model(for role: ModelRole) -> String {
        model.id.isEmpty ? Settings.defaultMainModel : model.qualified
    }

    /// Die gewählte Sprache (`language` ist immer einer der Codes, außer jemand setzt ihn im Code anders).
    public var appLanguage: AppLanguage { AppLanguage(code: language) ?? .fallback }

    public var thinkValue: JSONValue {
        switch think {
        case "false": .bool(false)
        case "true": .bool(true)
        default: .string(think)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case model, ollamaURL, think, keepAlive, pushToTalkKey, language
        case announceMs, maxSteps, trace, approvals, skills, disabledTools, shell, voice, notices, sessions
    }

    /// Vor V2 Aufgabe 8: `speakAnswers: true` hieß Vorlesen mit Apple. settings.json hat keine Schema-Version; das Fehlen von
    /// `voice` ist der alte Stand.
    private enum LegacyKeys: String, CodingKey { case speakAnswers, models }

    /// Unbekannte Schlüssel werden übergangen, auch die der entfernten Bildschirmbedienung (`overlaySeconds`, `dangerWords`) und
    /// `customInstructions` (seit V2 Aufgabe 5 die Datei `instructions.md`, der Umzug trägt es dorthin).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        if let m = try c.decodeIfPresent(ModelSelection.self, forKey: .model) {
            model = m
        } else if let name = try legacy.decodeIfPresent([String: String].self, forKey: .models)?[ModelRole.main.rawValue], !name.isEmpty {
            model = .ollama(name) // vor dem Cloud-Nachtrag: `models.main` war immer ein Ollama-Modell
        } else {
            model = d.model
        }
        ollamaURL = try c.decodeIfPresent(URL.self, forKey: .ollamaURL) ?? d.ollamaURL
        think = try c.decodeIfPresent(String.self, forKey: .think) ?? d.think
        keepAlive = try c.decodeIfPresent(String.self, forKey: .keepAlive) ?? d.keepAlive
        pushToTalkKey = try c.decodeIfPresent(PushToTalkKey.self, forKey: .pushToTalkKey) ?? d.pushToTalkKey
        language = try c.decodeIfPresent(String.self, forKey: .language).flatMap(AppLanguage.init(code:))?.rawValue ?? d.language
        announceMs = try c.decodeIfPresent(Int.self, forKey: .announceMs) ?? d.announceMs
        maxSteps = try c.decodeIfPresent(Int.self, forKey: .maxSteps) ?? d.maxSteps
        trace = try c.decodeIfPresent(Bool.self, forKey: .trace) ?? d.trace
        approvals = try c.decodeIfPresent(ApprovalSettings.self, forKey: .approvals) ?? d.approvals
        skills = try c.decodeIfPresent([String].self, forKey: .skills) ?? d.skills
        disabledTools = try c.decodeIfPresent([String].self, forKey: .disabledTools) ?? d.disabledTools
        shell = try c.decodeIfPresent(Bool.self, forKey: .shell) ?? d.shell
        if let v = try c.decodeIfPresent(VoiceSettings.self, forKey: .voice) {
            voice = v
        } else if try legacy.decodeIfPresent(Bool.self, forKey: .speakAnswers) == true {
            voice.tts.engine = .apple
        }
        notices = try c.decodeIfPresent(NoticeSettings.self, forKey: .notices) ?? d.notices
        sessions = (try? c.decodeIfPresent(SessionSettings.self, forKey: .sessions)).flatMap { $0 } ?? d.sessions
    }

    /// Decodes and validates; only loopback Ollama addresses are accepted (design 5.11).
    public static func decode(_ data: Data) throws -> Settings {
        let s: Settings
        do { s = try JSONDecoder().decode(Settings.self, from: data) } catch { throw SettingsError.invalid("\(error)") }
        try s.validate()
        return s
    }

    public func validate() throws {
        let host = ollamaURL.host?.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased() ?? ""
        guard ["127.0.0.1", "localhost", "::1"].contains(host) else {
            throw SettingsError.ollamaNotLoopback(ollamaURL.absoluteString)
        }
        if model.provider.isCloud, !ModelSelection.isValidCloudID(model.id) {
            throw SettingsError.invalid(L("Ungültige Modell-ID „%@“", model.id))
        }
        if let problem = pushToTalkKey.problem { throw SettingsError.invalid(L("Sprechtaste: %@", problem)) }
    }
}
