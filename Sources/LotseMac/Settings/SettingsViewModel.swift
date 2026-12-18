import AppKit
import Foundation
import LotseCore
import Observation

public struct ModelChoice: Equatable, Identifiable, Sendable {
    public var id: String { name }
    public var name: String
    public var installed: Bool
    public init(name: String, installed: Bool) { self.name = name; self.installed = installed }
}

/// Zustand des Einstellungsfensters; jede Änderung geht sofort in die Datei, der ConfigWatcher macht sie wirksam.
@Observable public final class SettingsViewModel {
    private let store: SettingsStore
    private let llm: any LLMClient
    /// Namen aus `listModels()`; nil, solange Ollama nicht geantwortet hat.
    private var installed: [String]?

    public private(set) var settings = Settings()
    public private(set) var modelChoices: [ModelChoice] = []
    public private(set) var modelsError: String?
    public private(set) var saveError: String?
    /// Welche Taste wird aufgenommen: die Sprechtaste oder das Kürzel für „Das musst du tun“.
    public enum KeyTarget: Sendable { case pushToTalk, list }
    /// Eine Taste wird gerade aufgenommen (`recordingTarget`).
    public private(set) var isRecordingKey = false
    public private(set) var recordingTarget = KeyTarget.pushToTalk
    /// Warum die zuletzt gedrückte Taste nicht übernommen wurde.
    public private(set) var keyError: String?
    /// Meldet Beginn (true) und Ende der Aufnahme; der Tasten-Abgriff ruht so lange.
    @ObservationIgnored public var onRecordingChange: (Bool) -> Void = { _ in }
    @ObservationIgnored private var recorder = PushToTalkRecorder()
    @ObservationIgnored private var monitor: Any?
    /// Hängt Änderungen hintereinander, damit Lesen-Ändern-Speichern nie zwei Änderungen überschreibt.
    private var pending: Task<Void, Never>?

    /// Die wirksamen Rückfrage-Werte (nil nur in Tests und Bildern): Änderungen hier gelten sofort, angezeigt und gespeichert
    /// wird nie ein unbestätigt gelockerter Stand aus der Datei.
    @ObservationIgnored private let rules: ApprovalRules?
    /// Nach jeder wirksamen Änderung, z. B. für den Hinweis in der Insel.
    @ObservationIgnored public var onApprovalsChanged: () -> Void = {}
    /// Eigene Anweisungen (`instructions.md`, wirksamer Stand).
    @ObservationIgnored private let instructionsStore: any InstructionsStoring
    /// Nach dem Speichern der eigenen Anweisungen (Prompt neu, Zwischenspeicher neu füllen).
    @ObservationIgnored public var onInstructionsChanged: () -> Void = {}
    /// Die wirksamen eigenen Anweisungen.
    public private(set) var instructions = ""
    /// API-Schlüssel der Cloud-Anbieter im Schlüsselbund (nil in Tests ohne Attrappe: Status unbekannt, nichts gelesen).
    @ObservationIgnored private let secrets: (any SecretStoring)?
    /// Je Cloud-Anbieter: liegt ein Schlüssel im Schlüsselbund? Nur Namen werden gelesen, nie Werte.
    public private(set) var keyStatus: [ModelProvider: Bool] = [:]
    /// Warum Setzen oder Löschen eines API-Schlüssels scheiterte.
    public private(set) var apiKeyError: String?
    /// Zuletzt gewähltes Ollama-Modell, für den Weg zurück von der Cloud.
    @ObservationIgnored private var lastOllamaModel: String?

    public init(
        store: SettingsStore, llm: any LLMClient,
        rules: ApprovalRules? = nil,
        instructions: any InstructionsStoring = InMemoryInstructions(),
        secrets: (any SecretStoring)? = nil
    ) {
        self.store = store
        self.llm = llm
        self.rules = rules
        self.secrets = secrets
        self.instructionsStore = instructions
        modelChoices = [ModelChoice(name: settings.model(for: .main), installed: true)]
        showInstructions(instructions.current())
    }

    /// Übernimmt den Stand des Stores, z. B. nachdem die Datei von außen geändert wurde.
    /// Stand des Stores mit den wirksamen Rückfrage-Werten.
    private func current() async -> Settings {
        let s = await store.current
        return rules?.overlay(s) ?? s
    }

    public func reload() async {
        show(await current())
        rebuildChoices()
        refreshKeys()
    }

    public func refreshModels() async {
        show(await current())
        do {
            installed = try await llm.listModels()
            modelsError = nil
        } catch {
            installed = nil
            modelsError = L("Ollama ist nicht erreichbar.")
        }
        rebuildChoices()
    }

    public func setModel(_ name: String, for role: ModelRole) async {
        await update { $0.model = .ollama(name) }
    }

    // MARK: Anbieter und Cloud-Modell

    /// Anbieter wählen: Cloud mit dem ersten bekannten Modell, Ollama mit dem zuletzt gewählten bzw. ersten installierten.
    /// Aus dem Reiter gilt es sofort (bestätigt); von außen gesetzt wartet ein Cloud-Modell im Reiter „Änderungen“.
    public func setProvider(_ provider: ModelProvider) async {
        guard provider != settings.model.provider else { return }
        let model: ModelSelection = provider.isCloud
            ? ModelSelection(provider: provider, id: provider.knownModels.first ?? "")
            : .ollama(lastOllamaModel ?? installed?.first ?? Settings.defaultMainModel)
        await update { $0.model = model }
    }

    /// Cloud-Modell-ID (bekannt oder frei eingegeben); ungültige IDs werden nicht gespeichert.
    public func setCloudModel(_ id: String) async {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard settings.model.provider.isCloud, id != settings.model.id else { return }
        guard ModelSelection.isValidCloudID(id) else {
            modelsError = L("Ungültige Modell-ID „%@“", id)
            return
        }
        modelsError = nil
        let provider = settings.model.provider
        await update { $0.model = ModelSelection(provider: provider, id: id) }
    }

    /// Schlüssel-Status neu lesen (nur Kontonamen im Schlüsselbund).
    public func refreshKeys() {
        guard let secrets else { return }
        let names = Set(secrets.names())
        keyStatus = Dictionary(uniqueKeysWithValues: ModelProvider.allCases.compactMap { p in p.keyName.map { (p, names.contains($0)) } })
    }

    /// Schlüssel setzen oder ersetzen; leer ändert nichts.
    public func setAPIKey(_ value: String, for provider: ModelProvider) {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let secrets, let name = provider.keyName, !value.isEmpty else { return }
        do {
            try secrets.set(name, value: value)
            apiKeyError = nil
        } catch {
            apiKeyError = L("Nicht gespeichert: %@", "\(error)")
        }
        refreshKeys()
    }

    public func deleteAPIKey(for provider: ModelProvider) {
        guard let secrets, let name = provider.keyName else { return }
        do {
            try secrets.delete(name)
            apiKeyError = nil
        } catch {
            apiKeyError = L("Nicht gelöscht: %@", "\(error)")
        }
        refreshKeys()
    }

    public func update(_ change: @escaping (inout Settings) -> Void) async {
        await enqueue(change).value
    }

    private func enqueue(_ change: @escaping (inout Settings) -> Void) -> Task<Void, Never> {
        let previous = pending
        let task = Task {
            await previous?.value
            // Erst von der Platte lesen: eine Verschärfung von außen, die der ConfigWatcher noch nicht geladen hat, bleibt erhalten.
            var next: Settings
            if let rules { next = rules.mergedForSave(await store.load()) } else { next = await store.current }
            change(&next)
            do {
                try await store.save(next)
                saveError = nil
                if let rules {
                    // Der Nutzer hat es im Reiter geändert: gilt sofort, ohne auf den ConfigWatcher zu warten.
                    rules.apply(next)
                    onApprovalsChanged()
                }
            } catch {
                saveError = L("Nicht gespeichert: %@", "\(error)")
            }
            show(await current())
            rebuildChoices()
        }
        pending = task
        return task
    }

    // MARK: Rückfragen

    /// Aus dem Reiter gilt der Modus sofort (der Nutzer stellt selbst um; nur Lockerungen von außen brauchen eine Bestätigung).
    public func selectLevel(_ level: ApprovalLevel) async {
        await update { $0.approvals.level = level }
    }

    /// Prüfer-Modell (ein installiertes Ollama-Modell); nil = wie das Hauptmodell. Aus dem Reiter gilt es sofort.
    public func setJudge(_ name: String?) async {
        await update { $0.approvals.judge = name.map(ModelSelection.ollama) }
    }

    /// Eigene Anweisungen (Abschnitt 2, seit V2 Aufgabe 5 `instructions.md`): aus dem Reiter gelten sie sofort.
    public func setCustomInstructions(_ text: String) async {
        let value = String(text.prefix(InstructionsSource.maxCharacters))
        do {
            try instructionsStore.save(value)
            saveError = nil
        } catch {
            saveError = L("Nicht gespeichert: %@", error.localizedDescription)
        }
        showInstructions(instructionsStore.current())
        onInstructionsChanged()
    }

    private var draftText = ""
    /// Text im Feld „Eigene Anweisungen“, höchstens 4000 Zeichen. Folgt dem gespeicherten Stand, solange er nicht geändert ist.
    public var instructionsDraft: String {
        get { draftText }
        set { draftText = String(newValue.prefix(InstructionsSource.maxCharacters)) }
    }

    /// Speichert das Feld, falls geändert (Fokus weg, „Sichern“, Fenster zu).
    public func commitInstructions() async {
        guard draftText != instructions else { return }
        await setCustomInstructions(draftText)
    }

    /// Neuer wirksamer Stand der Anweisungen; ein ungeändertes Feld folgt ihm, ein angefangener Text bleibt.
    private func showInstructions(_ text: String) {
        if draftText == instructions { draftText = text }
        instructions = text
    }

    /// Neuer Stand.
    private func show(_ s: Settings) {
        settings = s
        if s.model.provider == .ollama { lastOllamaModel = s.model.id }
        showInstructions(instructionsStore.current())
    }

    // MARK: Sprechtaste aufnehmen

    public func startRecordingKey(_ target: KeyTarget = .pushToTalk) {
        guard !isRecordingKey else { return }
        recordingTarget = target
        recorder = PushToTalkRecorder()
        keyError = nil
        isRecordingKey = true
        onRecordingChange(true)
        // Das Einstellungsfenster ist vorn: ein lokaler Monitor sieht die Tasten vor Menü-Kurzbefehlen.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            let raw = RawInputEvent(
                kind: event.type == .keyDown ? .keyDown : event.type == .keyUp ? .keyUp : .flagsChanged,
                keyCode: Int(event.keyCode), flags: UInt64(event.modifierFlags.rawValue)
            )
            return self?.record(raw) == true ? nil : event
        }
    }

    public func stopRecordingKey() {
        guard isRecordingKey else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        keyError = nil
        isRecordingKey = false
        onRecordingChange(false)
    }

    /// Ein Tastenereignis während der Aufnahme; `true` heißt verschlucken (Tasten ja, Modifier nicht).
    @discardableResult public func record(_ e: RawInputEvent) -> Bool {
        guard isRecordingKey else { return false }
        switch recorder.feed(e) {
        case nil:
            break
        case .cancelled:
            stopRecordingKey()
        case .rejected(let message):
            keyError = message
        case .recorded(let key) where recordingTarget == .list:
            if let problem = AttentionList.keyProblem(key, pushToTalk: settings.pushToTalkKey) {
                keyError = problem
            } else {
                stopRecordingKey()
                _ = enqueue { $0.sessions.listKey = key }
            }
        case .recorded(let key):
            stopRecordingKey()
            _ = enqueue { $0.pushToTalkKey = key }
        }
        return e.kind != .flagsChanged
    }

    /// Sprache für alles (V2 Aufgabe 9): Prompt, Zeitzeile, Spracherkennung und Stimme ab dem nächsten Zug, die Oberfläche
    /// nach dem Neustart (`uiLanguage`).
    public func setLanguage(_ value: AppLanguage) async {
        await update { $0.language = value.rawValue }
    }

    /// Sprache, in der die Oberfläche gerade läuft (beim Start gesetzt).
    public var uiLanguage: AppLanguage { L10n.language }

    /// Auswahl für „Nachdenken“; ein anderer Wert aus der Datei (z. B. „medium“) bleibt wählbar statt ohne Eintrag zu stehen.
    public static func thinkChoices(current: String) -> [String] {
        let base = ["false", "low", "high"]
        return base.contains(current) ? base : base + [current]
    }

    /// Anzeige im Menü „Nachdenken“; gespeichert bleibt der Wert, ein unbekannter erscheint unverändert.
    public static func thinkLabel(_ value: String) -> String {
        switch value {
        case "false": L("Aus")
        case "low": L("Niedrig")
        case "high": L("Hoch")
        default: value
        }
    }

    private func rebuildChoices() {
        guard settings.model.provider == .ollama else { return } // Cloud: bekannte IDs aus `ModelProvider.knownModels`
        let selected = settings.model(for: .main)
        guard let installed else {
            modelChoices = [ModelChoice(name: selected, installed: true)] // unbekannt, nicht „nicht installiert“
            return
        }
        var choices = installed.map { ModelChoice(name: $0, installed: true) }
        if !installed.contains(selected) { choices.insert(ModelChoice(name: selected, installed: false), at: 0) }
        modelChoices = choices
    }
}
