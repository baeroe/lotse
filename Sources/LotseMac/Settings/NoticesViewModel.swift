import AppKit
import Foundation
import LotseCore
import Observation

/// Zustand des Reiters „Meldungen“ (Design-Nachtrag Meldungen): Quellen (herdr, `Lotse notify`, ntfy), Mindest-Priorität, Töne,
/// Vorlesen, Token für ntfy und eine Probe-Meldung; dazu der Abschnitt „Agenten“ (Design-Nachtrag Sitzungen): Prozesse erkennen,
/// Hooks annehmen, Pills, Hooks je Agent einrichten/entfernen. Gespeichert wird über `SettingsViewModel`; im Reiter Gesetztes
/// gilt als bestätigt (auch ein ntfy-Feed).
@Observable public final class NoticesViewModel {
    private let settingsModel: SettingsViewModel
    @ObservationIgnored private let secrets: any SecretStoring
    @ObservationIgnored private let sounds: () -> [String]
    @ObservationIgnored private let play: (String) -> Void
    @ObservationIgnored private let waitingFeed: () -> NoticeFeedChange?
    /// Hooks einrichten; nil = keine Knöpfe (Bilder ohne echtes Home).
    @ObservationIgnored private let hooks: HookInstaller?
    /// Wie viele Sitzungen Lotse gerade kennt.
    @ObservationIgnored private let sessionCount: () -> Int
    /// Probe-Meldung (die App reicht sie durch dieselbe Anzeige wie echte).
    @ObservationIgnored public var onTest: (() -> Void)?
    /// „Prüfen …“ beim Hinweis auf einen wartenden ntfy-Feed.
    @ObservationIgnored public var onReview: (() -> Void)?

    public private(set) var hasToken = false
    public private(set) var tokenError: String?
    public private(set) var ntfyError: String?
    /// Ein von außen gesetzter ntfy-Feed wartet im Reiter „Änderungen“.
    public private(set) var feedWaiting: NoticeFeedChange?
    public private(set) var soundChoices: [String] = []
    /// Hooks je Agent, ohne Agenten, die es hier nicht gibt.
    public private(set) var hookStates: [HookInstaller.State] = []
    public private(set) var hookMessage: String?
    public private(set) var hookError: String?
    public private(set) var knownSessions = 0
    /// Erkannte Agenten (`AgentDetection.installed`, auch nur über den Befehl im PATH): stehen in der Liste, auch wenn ihr
    /// Konfigurationsordner noch fehlt („Nicht gefunden“, erst einmal starten).
    public var detectedAgents: [HookAgent] = [] { didSet { if detectedAgents != oldValue { refreshAgents() } } }

    public init(settings: SettingsViewModel, secrets: any SecretStoring = KeychainSecrets(), sounds: @escaping () -> [String] = NoticesViewModel.systemSounds,
                play: @escaping (String) -> Void = { NSSound(named: NSSound.Name($0))?.play() },
                waitingFeed: @escaping () -> NoticeFeedChange? = { nil }, hooks: HookInstaller? = nil,
                hookStates: [HookInstaller.State]? = nil, sessionCount: @escaping () -> Int = { 0 }) {
        settingsModel = settings
        self.secrets = secrets
        self.sounds = sounds
        self.play = play
        self.waitingFeed = waitingFeed
        self.hooks = hooks
        self.sessionCount = sessionCount
        if let hookStates { self.hookStates = hookStates }
    }

    public var notices: NoticeSettings { settingsModel.settings.notices }
    public var sessions: SessionSettings { settingsModel.settings.sessions }
    public var canChangeHooks: Bool { hooks != nil }
    public var saveError: String? { settingsModel.saveError }

    public func reload() async {
        await settingsModel.reload()
        hasToken = secrets.names().contains(NtfyFeed.tokenName)
        soundChoices = sounds()
        feedWaiting = waitingFeed()
        refreshAgents()
    }

    /// Hook-Status neu lesen (liest nur kleine Dateien) und Sitzungen zählen.
    public func refreshAgents() {
        if let hooks {
            hookStates = HookAgent.allCases.map(hooks.state).filter { $0.status != .missing || detectedAgents.contains($0.agent) }
        }
        knownSessions = sessionCount()
    }

    /// Sitzungen geändert: nur der Zähler (der Hook-Status ändert sich dadurch nicht).
    public func sessionsChanged() { knownSessions = sessionCount() }

    public func updateSessions(_ change: @escaping (inout SessionSettings) -> Void) async {
        await settingsModel.update { change(&$0.sessions) }
    }

    /// Hooks einrichten (`install: true`) oder Lotses eigene entfernen; Ergebnis als Zeile unter dem Abschnitt.
    public func changeHooks(_ agent: HookAgent, install: Bool) {
        guard let hooks else { return }
        do {
            let outcome = try install ? hooks.install(agent) : hooks.uninstall(agent)
            hookError = nil
            switch outcome {
            case .unchanged: hookMessage = L("%@: nichts zu ändern.", agent.title)
            case .changed: hookMessage = install ? L("%@: Hooks eingerichtet.", agent.title) : L("%@: Hooks entfernt.", agent.title)
            }
        } catch {
            hookMessage = nil
            hookError = "\(agent.title): \(error.localized)"
        }
        refreshAgents()
    }

    /// Zeile je Status.
    public static func hookStatusText(_ status: HookInstaller.Status) -> String {
        switch status {
        case .missing: L("Nicht gefunden")
        case .off: L("Keine Hooks")
        case .on: L("Hooks eingerichtet")
        case .outdated: L("Veraltet: neu einrichten")
        case .broken(let why): why
        }
    }

    /// Namen der Systemtöne (`/System/Library/Sounds`, ohne Endung), sortiert.
    nonisolated public static func systemSounds() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: "/System/Library/Sounds")) ?? []
        return names.filter { $0.hasSuffix(".aiff") }.map { String($0.dropLast(5)) }.filter { NoticeSettings.soundName($0) == $0 }.sorted()
    }

    public func update(_ change: @escaping (inout NoticeSettings) -> Void) async {
        await settingsModel.update { change(&$0.notices) }
    }

    /// Ton wählen und gleich vorspielen.
    public func setSound(_ name: String, urgent: Bool) async {
        let name = NoticeSettings.soundName(name)
        await update { urgent ? ($0.urgentSound = name) : ($0.sound = name) }
        if !name.isEmpty { play(name) }
    }

    /// Server und Topic prüfen; ungültig bleibt der alte Wert und der Reiter zeigt den Fehler. Leer ist erlaubt (dann verbindet nichts).
    public func setNtfy(server: String, topic: String) async {
        let server = server.trimmingCharacters(in: .whitespacesAndNewlines), topic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = Self.ntfyProblem(server: server, topic: topic) {
            ntfyError = problem
            return
        }
        ntfyError = nil
        await update { $0.ntfy.server = server; $0.ntfy.topic = topic }
    }

    static func ntfyProblem(server: String, topic: String) -> String? {
        if !server.isEmpty {
            guard let base = VoiceEndpoint.base(server) else { return L("Nur http- oder https-Adressen mit Host, ohne Benutzername und Passwort.") }
            if base.scheme?.lowercased() != "https", !VoiceEndpoint.isLocalNetwork(host: base.host() ?? "") {
                return L("http nur im eigenen Netz, sonst https.")
            }
        }
        if !topic.isEmpty, !NtfyFeed.isValidTopic(topic) { return L("Topic: nur Buchstaben, Ziffern, „_“ und „-“, höchstens 64 Zeichen.") }
        return nil
    }

    /// Eingeschaltet, aber ohne Server oder Topic: es verbindet nichts.
    public var ntfyIncomplete: Bool { notices.ntfy.enabled && notices.ntfy.target == nil }

    public func setToken(_ value: String) {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        do {
            try secrets.set(NtfyFeed.tokenName, value: value)
            tokenError = nil
        } catch {
            tokenError = L("Nicht gespeichert: %@", "\(error)")
        }
        hasToken = secrets.names().contains(NtfyFeed.tokenName)
    }

    public func deleteToken() {
        do {
            try secrets.delete(NtfyFeed.tokenName)
            tokenError = nil
        } catch {
            tokenError = L("Nicht gelöscht: %@", "\(error)")
        }
        hasToken = secrets.names().contains(NtfyFeed.tokenName)
    }

    /// Bezeichnung je Priorität (1–5 wie ntfy).
    public static func priorityTitle(_ p: Int) -> String {
        switch p {
        case 1: L("Alle (ab 1)")
        case 2: L("Ab 2 (niedrig)")
        case 3: L("Ab 3 (normal)")
        case 4: L("Ab 4 (hoch, dringend)")
        default: L("Nur 5 (sehr dringend)")
        }
    }
}
