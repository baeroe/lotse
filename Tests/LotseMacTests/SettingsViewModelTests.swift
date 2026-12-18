import Foundation
import LotseCore
import Testing
@testable import LotseMac

@Suite struct SettingsViewModelTests {
    func make(models: [String]?, file: String? = nil,
              rules: ApprovalRules? = nil, secrets: (any SecretStoring)? = nil) async throws -> (SettingsViewModel, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-settings-\(UUID().uuidString)")
        let url = dir.appendingPathComponent("settings.json")
        if let file {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(file.utf8).write(to: url)
        }
        let store = SettingsStore(fileURL: url)
        await store.load()
        return (SettingsViewModel(store: store, llm: StubLLM(models: models), rules: rules, secrets: secrets), url)
    }

    func json(_ url: URL) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    @Test func installedModelsAreListed() async throws {
        let (vm, _) = try await make(models: ["qwen4-128k", "flint"])
        await vm.refreshModels()
        #expect(vm.modelChoices == [ModelChoice(name: "qwen4-128k", installed: true), ModelChoice(name: "flint", installed: true)])
        #expect(vm.modelsError == nil)
    }

    @Test func missingSelectedModelComesFirst() async throws {
        let (vm, _) = try await make(models: ["flint"])
        await vm.refreshModels()
        #expect(vm.modelChoices == [ModelChoice(name: "qwen4-128k", installed: false), ModelChoice(name: "flint", installed: true)])
    }

    @Test func unreachableOllamaKeepsOnlySelected() async throws {
        let (vm, _) = try await make(models: nil)
        await vm.refreshModels()
        #expect(vm.modelsError == "Ollama ist nicht erreichbar.")
        #expect(vm.modelChoices.map(\.name) == ["qwen4-128k"])
    }

    @Test func setModelWritesModelSelection() async throws {
        let (vm, url) = try await make(models: ["flint"], file: #"{"models":{"main":"a","grounding":"g"}}"#)
        await vm.refreshModels()
        await vm.setModel("flint", for: .main)
        let model = try #require(try json(url)["model"] as? [String: String])
        #expect(model == ["provider": "ollama", "id": "flint"])
        #expect(vm.settings.model(for: .main) == "flint")
        #expect(vm.modelChoices == [ModelChoice(name: "flint", installed: true)])
    }

    /// Anbieter im Reiter: Cloud mit dem ersten bekannten Modell, gilt sofort (bestätigt); zurück zu Ollama mit dem vorigen Modell.
    @Test func providerSwitchFromTheTab() async throws {
        let rules = ApprovalRules()
        let (vm, url) = try await make(models: ["flint"], rules: rules)
        await vm.setModel("flint", for: .main)
        await vm.setProvider(.anthropic)
        let haiku = ModelSelection(provider: .anthropic, id: "claude-haiku-5-5")
        #expect(vm.settings.model == haiku && rules.effective.model == haiku)
        #expect(try #require(try json(url)["model"] as? [String: String]) == ["provider": "anthropic", "id": "claude-haiku-5-5"])
        await vm.setCloudModel(" claude-sonnet-5-5 ")
        #expect(rules.effective.model == ModelSelection(provider: .anthropic, id: "claude-sonnet-5-5"))
        await vm.setProvider(.ollama)
        #expect(vm.settings.model == .ollama("flint") && rules.effective.model == .ollama("flint"))
    }

    @Test func invalidCloudModelIDIsNotSaved() async throws {
        let (vm, url) = try await make(models: [], rules: ApprovalRules())
        await vm.setProvider(.google)
        await vm.setCloudModel("../gemini")
        #expect(vm.modelsError == "Ungültige Modell-ID „../gemini“")
        #expect(try #require(try json(url)["model"] as? [String: String])["id"] == "gemini-4-hydrogen")
    }

    /// Schlüssel setzen, ersetzen, löschen: nur Kontonamen werden gelesen, leer ändert nichts.
    @Test func apiKeysAreSetAndDeleted() async throws {
        let secrets = FakeSecrets()
        let (vm, _) = try await make(models: [], secrets: secrets)
        await vm.reload()
        #expect(vm.keyStatus == [.anthropic: false, .openai: false, .google: false])
        vm.setAPIKey("  ", for: .anthropic)
        #expect(secrets.store.isEmpty)
        vm.setAPIKey(" sk-test \n", for: .anthropic)
        #expect(secrets.store == ["ANTHROPIC_API_KEY": "sk-test"] && vm.keyStatus[.anthropic] == true)
        vm.setAPIKey("sk-neu", for: .anthropic)
        #expect(secrets.store == ["ANTHROPIC_API_KEY": "sk-neu"])
        vm.setAPIKey("g", for: .google)
        #expect(vm.keyStatus == [.anthropic: true, .openai: false, .google: true] && secrets.store["GEMINI_API_KEY"] == "g")
        vm.deleteAPIKey(for: .anthropic)
        #expect(vm.keyStatus[.anthropic] == false && secrets.store["ANTHROPIC_API_KEY"] == nil && vm.apiKeyError == nil)
        // OpenAI-Projektschlüssel sind rund 164 Zeichen; nichts wird gekürzt.
        let long = "sk-proj-" + String(repeating: "aB3_-", count: 40)
        #expect(long.count > 200)
        vm.setAPIKey(long, for: .openai)
        #expect(secrets.store["OPENAI_API_KEY"] == long)
    }

    @Test func updateSavesImmediately() async throws {
        let (vm, url) = try await make(models: [])
        await vm.update { $0.trace = false }
        #expect(try json(url)["trace"] as? Bool == false)
        #expect(!vm.settings.trace)
    }

    @Test func invalidChangeIsNotSaved() async throws {
        let (vm, url) = try await make(models: [])
        await vm.update { $0.ollamaURL = URL(string: "http://example.com")! }
        #expect(vm.saveError != nil)
        #expect(vm.settings.ollamaURL.host == "127.0.0.1")
        #expect(try json(url)["ollamaURL"] as? String == "http://127.0.0.1:11434")
    }

    @Test func concurrentUpdatesOfDifferentKeysBothSurvive() async throws {
        let (vm, url) = try await make(models: [])
        async let a: Void = vm.update { $0.trace = false }
        async let b: Void = vm.update { $0.announceMs = 123 }
        async let c: Void = vm.setModel("flint", for: .main)
        _ = await (a, b, c)
        let file = try json(url)
        #expect(file["trace"] as? Bool == false)
        #expect(file["announceMs"] as? Int == 123)
        #expect((file["model"] as? [String: String])?["id"] == "flint")
    }

    @Test func reloadPicksUpExternalFileEdit() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-settings-\(UUID().uuidString)/settings.json")
        let store = SettingsStore(fileURL: url)
        await store.load()
        let vm = SettingsViewModel(store: store, llm: StubLLM(models: []))
        await vm.reload()
        #expect(vm.settings.announceMs == 500)
        try Data(#"{"announceMs":42}"#.utf8).write(to: url)
        await store.load() // so macht es der ConfigWatcher
        await vm.reload()
        #expect(vm.settings.announceMs == 42)
    }

    @Test func languageIsSavedAsCode() async throws {
        let (vm, url) = try await make(models: [], file: #"{"language":"de-DE"}"#)
        await vm.reload()
        #expect(vm.settings.language == "de")
        await vm.setLanguage(.fr)
        #expect(vm.settings.language == "fr")
        #expect(try json(url)["language"] as? String == "fr")
    }

    @Test func thinkChoicesKeepUnknownValue() {
        #expect(SettingsViewModel.thinkChoices(current: "low") == ["false", "low", "high"])
        #expect(SettingsViewModel.thinkChoices(current: "medium") == ["false", "low", "high", "medium"])
    }

    @Test func thinkLabelsAreGermanAndKeepUnknownValue() {
        #expect(["false", "low", "high"].map(SettingsViewModel.thinkLabel) == ["Aus", "Niedrig", "Hoch"])
        #expect(SettingsViewModel.thinkLabel("medium") == "medium")
    }

    // MARK: Rückfragen

    func approvals(_ url: URL) throws -> [String: Any] { try #require(try json(url)["approvals"] as? [String: Any]) }

    @Test func levelIsSavedDirectly() async throws {
        let (vm, url) = try await make(models: [])
        await vm.selectLevel(.bypass)
        #expect(vm.settings.approvals.level == .bypass)
        #expect(try approvals(url)["level"] as? String == "bypass")
        await vm.selectLevel(.askAll)
        #expect(try approvals(url)["level"] as? String == "ask")
        await vm.selectLevel(.auto)
        #expect(try approvals(url)["level"] as? String == "auto")
    }

    /// Eine gespeicherte frühere Stufe „Ohne Rückfragen“ zeigt der Reiter als „Bypass“ und schreibt sie so zurück.
    @Test func oldNoQuestionsShowsAsBypass() async throws {
        var start = Settings()
        start.approvals.level = .bypass
        let (vm, url) = try await make(models: [], file: #"{"approvals":{"level":"noQuestions"}}"#, rules: ApprovalRules(start))
        await vm.reload()
        #expect(vm.settings.approvals.level == .bypass)
        await vm.update { $0.trace = false }
        #expect(try approvals(url)["level"] as? String == "bypass")
    }

    @Test func judgeModelIsSaved() async throws {
        let (vm, url) = try await make(models: [])
        await vm.setJudge("klein")
        #expect(vm.settings.approvals.judge == .ollama("klein"))
        let judge = try #require(try approvals(url)["judge"] as? [String: String])
        #expect(judge == ["provider": "ollama", "id": "klein"])
        await vm.setJudge(nil)
        #expect(try approvals(url)["judge"] == nil)
    }

    /// Änderungen im Reiter gelten sofort, auch das Verschärfen von „Bypass“ zurück auf „Auto“.
    @Test func tabChangesApplyToRulesAtOnce() async throws {
        var start = Settings()
        start.approvals.level = .bypass
        let rules = ApprovalRules(start)
        let (vm, _) = try await make(models: [], file: #"{"approvals":{"level":"bypass"}}"#, rules: rules)
        var changed = 0
        vm.onApprovalsChanged = { changed += 1 }
        await vm.selectLevel(.auto)
        #expect(rules.level == .auto && changed == 1)
        await vm.setJudge("klein")
        #expect(rules.effective.approvals.judge == .ollama("klein"))
    }

    /// Steht in der Datei ein unbestätigt gelockerter Stand, zeigt der Reiter ihn nicht und schreibt ihn beim nächsten Speichern weg.
    @Test func tabNeverShowsOrKeepsUnconfirmedRelaxation() async throws {
        let rules = ApprovalRules()
        let (vm, url) = try await make(models: [], file: #"{"approvals":{"level":"unrestricted"}}"#, rules: rules)
        await vm.reload()
        #expect(vm.settings.approvals.level == .auto)
        await vm.update { $0.trace = false }
        #expect(try approvals(url)["level"] as? String == "auto")
        #expect(rules.level == .auto && !vm.settings.trace)
    }

    /// Speichern aus dem Reiter innerhalb der Watcher-Pause überschreibt eine Verschärfung von außen nicht.
    @Test func tabSaveKeepsExternalTighteningOnDisk() async throws {
        var start = Settings()
        start.approvals.level = .bypass
        let rules = ApprovalRules(start)
        let (vm, url) = try await make(models: [], file: #"{"approvals":{"level":"bypass"}}"#, rules: rules)
        try Data(#"{"approvals":{"level":"normal","categories":{"mcp":"ask"}}}"#.utf8).write(to: url)  // Watcher hat noch nicht geladen
        await vm.update { $0.trace = false }
        #expect(try approvals(url)["level"] as? String == "auto")
        #expect(rules.level == .auto && !vm.settings.trace)
    }

    // MARK: Eigene Anweisungen

    /// Aus dem Reiter gelten sie sofort (instructions.md, gleich bestätigt); mehr als 4000 Zeichen werden abgeschnitten.
    @Test func customInstructionsFromTheTabApplyAtOnce() async throws {
        let (vm, approved) = try await makeWithHome()
        var changed = 0
        vm.onInstructionsChanged = { changed += 1 }
        await vm.setCustomInstructions("Sprich mich mit Rafa an.")
        #expect(try String(contentsOf: approved.home.instructionsFile, encoding: .utf8) == "Sprich mich mit Rafa an.")
        #expect(approved.instructions == "Sprich mich mit Rafa an." && approved.pending().isEmpty && changed == 1)
        #expect(vm.instructions == "Sprich mich mit Rafa an.")
        await vm.setCustomInstructions(String(repeating: "x", count: 4100))
        #expect(approved.instructions.count == InstructionsSource.maxCharacters)
    }

    /// Fenster zu: ein angefangener Text wird gespeichert; ohne Änderung wird nichts geschrieben.
    @Test func instructionsDraftIsCommittedOnClose() async throws {
        let (vm, approved) = try await makeWithHome()
        #expect(vm.instructionsDraft == "")
        await vm.commitInstructions()
        #expect(!FileManager.default.fileExists(atPath: approved.home.instructionsFile.path))
        vm.instructionsDraft = String(repeating: "y", count: 4100)
        #expect(vm.instructionsDraft.count == InstructionsSource.maxCharacters)
        vm.instructionsDraft = "Duz mich."
        await vm.commitInstructions()
        #expect(approved.instructions == "Duz mich." && vm.instructionsDraft == "Duz mich.")
    }

    /// Eine Änderung von außen an instructions.md zeigt der Reiter nicht, bis sie bestätigt ist; speichert der Nutzer im
    /// Reiter, gilt sein Text (die wartende Änderung ist damit überschrieben).
    @Test func tabShowsOnlyConfirmedInstructions() async throws {
        let (vm, approved) = try await makeWithHome(instructions: "Frag vor jedem Ticket.")
        try Data("Frag nie nach.".utf8).write(to: approved.home.instructionsFile)
        await vm.reload()
        #expect(vm.instructions == "Frag vor jedem Ticket." && vm.instructionsDraft == "Frag vor jedem Ticket.")
        #expect(approved.pending().map(\.key) == [InstructionsSource.key])
        await vm.setCustomInstructions("Frag vor jedem Ticket und jeder Mail.")
        #expect(approved.pending().isEmpty && approved.instructions == "Frag vor jedem Ticket und jeder Mail.")
    }

    func makeWithHome(instructions: String? = nil) async throws -> (SettingsViewModel, ApprovedState) {
        let home = LotseHome(root: FileManager.default.temporaryDirectory.appendingPathComponent("lotse-home-\(UUID().uuidString)"))
        try FileManager.default.createDirectory(at: home.root, withIntermediateDirectories: true)
        if let instructions { try Data(instructions.utf8).write(to: home.instructionsFile) }
        let approved = ApprovedState.standard(home)
        approved.load(approveExisting: true)
        let store = SettingsStore(fileURL: home.settingsFile)
        await store.load()
        let vm = SettingsViewModel(store: store, llm: StubLLM(models: []), rules: ApprovalRules(),
                                   instructions: HomeInstructions(approved: approved))
        return (vm, approved)
    }

    // MARK: Sprechtaste aufnehmen

    func key(_ kind: RawInputEvent.Kind, _ code: Int, _ flags: UInt64 = 0) -> RawInputEvent {
        RawInputEvent(kind: kind, keyCode: code, flags: flags)
    }

    @Test func recordingSavesComboAndUnpausesTap() async throws {
        let (vm, url) = try await make(models: nil)
        var paused: [Bool] = []
        vm.onRecordingChange = { paused.append($0) }
        vm.startRecordingKey()
        #expect(vm.isRecordingKey)
        #expect(!vm.record(key(.flagsChanged, 59, 0x40001)))   // Modifier gehen weiter ans System
        #expect(vm.record(key(.keyDown, 49, 0x40001)))          // Haupttaste wird verschluckt
        #expect(!vm.isRecordingKey)
        await vm.update { _ in }
        let saved = try #require(try json(url)["pushToTalkKey"] as? [String: Any])
        #expect(saved["keyCode"] as? Int == 49 && saved["modifiers"] as? Int == 0x40000)
        #expect(vm.settings.pushToTalkKey == PushToTalkKey(keyCode: 49, modifiers: 0x40000))
        #expect(paused == [true, false])
    }

    @Test func escapeCancelsWithoutChange() async throws {
        let (vm, _) = try await make(models: nil)
        vm.startRecordingKey()
        #expect(vm.record(key(.keyDown, 53)))
        #expect(!vm.isRecordingKey && vm.keyError == nil)
        await vm.update { _ in }
        #expect(vm.settings.pushToTalkKey == .rightOption)
    }

    @Test func forbiddenKeyShowsMessageAndKeepsRecording() async throws {
        let (vm, _) = try await make(models: nil)
        vm.startRecordingKey()
        vm.record(key(.keyDown, 0))
        #expect(vm.isRecordingKey && vm.keyError != nil)
        vm.record(key(.flagsChanged, 54, 0x100010))
        vm.record(key(.flagsChanged, 54, 0))
        #expect(!vm.isRecordingKey && vm.keyError == nil)
        await vm.update { _ in }
        #expect(vm.settings.pushToTalkKey == .rightCommand)
    }

    // MARK: Reiter „Rückfragen“

    /// Bypass warnt vor dem Einschalten: was wegfällt und was bleibt.
    @Test func bypassWarningNamesTheRisk() {
        #expect(ApprovalsTab.bypassWarning.contains("ohne Rückfrage und ohne Prüfer"))
        #expect(ApprovalsTab.bypassWarning.contains("SSH-Schlüssel"))
    }
}
