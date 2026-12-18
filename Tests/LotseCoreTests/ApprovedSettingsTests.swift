import Foundation
import Testing
@testable import LotseCore

/// Bestätigter Stand der maßgeblichen Felder aus settings.json: beim Start gilt er statt der Datei (Fix-Runde 1, Aufgabe 8).
/// Temp-Ordner je Test, nie `~/.lotse`.
@Suite struct ApprovedSettingsTests {
    func home() throws -> LotseHome {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-settings-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return LotseHome(root: d.resolvingSymlinksInPath())
    }

    /// Ein Start wie in der App: bestätigten Stand laden, Ausgangsstand anwenden, die Datei wie eine Änderung von außen werten,
    /// danach festhalten, was gilt.
    func launch(_ h: LotseHome, file: Settings, firstStart: Bool = false) -> (ApprovalRules, PendingRelaxation?, ApprovedSettings) {
        let state = ApprovedState.standard(h)
        let loaded = state.load(approveExisting: firstStart)
        let approved = ApprovedSettings(state)
        let rules = ApprovalRules()
        rules.apply(approved.startBase(file: file, loaded: loaded))
        let pending = rules.applyExternal(file)
        approved.record(rules)
        return (rules, pending, approved)
    }

    var endpoint: Settings {
        var s = Settings()
        s.voice.stt.engine = .openAICompatible
        s.voice.stt.url = "http://whisper.local:8080"
        return s
    }

    @Test func firstStartApprovesTheFile() throws {
        let h = try home()
        var file = endpoint
        file.approvals.level = .bypass
        let (rules, pending, _) = launch(h, file: file, firstStart: true)
        #expect(pending == nil && rules.effective.approvals.level == .bypass)
        #expect(rules.effective.voice.stt.target == "http://whisper.local:8080")
        // Nächster Start mit derselben Datei: nichts zu fragen.
        let (again, next, _) = launch(h, file: file)
        #expect(next == nil && again.effective.voice.stt.engine == .openAICompatible)
    }

    @Test func endpointWrittenWhileClosedWaitsForConfirmation() throws {
        let h = try home()
        _ = launch(h, file: Settings(), firstStart: true)
        // Lotse beendet, jemand setzt einen Endpunkt in settings.json.
        let (rules, pending, approved) = launch(h, file: endpoint)
        #expect(rules.effective.voice.stt.engine == .apple)
        let p = try #require(pending)
        #expect(p.voiceEndpoints.map(\.kind) == [.stt] && p.strict.voice.stt.engine == .apple)
        // Neustart ohne Antwort: wartet weiter (die Datei ist zurückgeschrieben, aber auch die angefragte fragt erneut).
        let (still, again, _) = launch(h, file: endpoint)
        #expect(still.effective.voice.stt.engine == .apple && again != nil)
        // Übernehmen: gilt, und beim nächsten Start ohne Frage.
        let confirmed = try #require(rules.confirm(p, onto: endpoint))
        #expect(confirmed.voice.stt.target == "http://whisper.local:8080")
        approved.record(rules)
        let (after, none, _) = launch(h, file: endpoint)
        #expect(none == nil && after.effective.voice.stt.target == "http://whisper.local:8080")
    }

    @Test func approvalLevelWrittenWhileClosedWaitsForConfirmation() throws {
        let h = try home()
        _ = launch(h, file: Settings(), firstStart: true)
        var file = Settings()
        file.approvals.level = .bypass
        file.approvals.judge = .ollama("klein")
        file.skills = ["ticket"]
        let (rules, pending, _) = launch(h, file: file)
        #expect(rules.level == .auto && rules.effective.approvals.judge == nil && rules.effective.skills.isEmpty)
        let p = try #require(pending)
        #expect(p.addedSkills == ["ticket"] && !p.changes.isEmpty)
        rules.reject()
        // Abgelehnt: auch nach dem Neustart gilt weiter „Auto“.
        let (after, _, _) = launch(h, file: file)
        #expect(after.level == .auto)
    }

    /// Verschärfen bei beendetem Lotse gilt sofort und wird zum bestätigten Stand: ein späteres Zurückdrehen fragt.
    @Test func restrictionWhileClosedAppliesAndSettles() throws {
        let h = try home()
        var loose = endpoint
        loose.approvals.level = .bypass
        loose.disabledTools = []
        _ = launch(h, file: loose, firstStart: true)
        var strict = Settings()
        strict.disabledTools = ["wetter"]
        let (rules, pending, _) = launch(h, file: strict)
        #expect(pending == nil && rules.level == .auto && rules.effective.voice.stt.engine == .apple)
        #expect(rules.effective.disabledTools == ["wetter"])
        let (_, back, _) = launch(h, file: loose)
        let p = try #require(back)
        #expect(p.enabledTools == ["wetter"] && p.voiceEndpoints.map(\.kind) == [.stt])
    }

    /// approved.json kaputt oder ohne Art `settings` (ältere Version): die strengen Standardwerte („Alles fragen“), Lockerungen warten.
    @Test func unreadableApprovesNothing() throws {
        let h = try home()
        var file = endpoint
        file.approvals.level = .bypass
        file.voice.tts.engine = .openAICompatible
        file.voice.tts.url = "http://kokoro.local:8880"
        let (rules, pending, _) = launch(h, file: file)
        #expect(rules.level == .askAll && rules.effective.voice.stt.engine == .apple && rules.effective.voice.tts.engine == .off)
        #expect(pending != nil)
        // Kopie passt nicht mehr zum Hash: wieder nichts bestätigt.
        try Data("{}".utf8).write(to: h.approvedCopies.appendingPathComponent("settings/settings/settings.json"))
        let (again, _, _) = launch(h, file: file)
        #expect(again.level == .askAll)
    }

    /// Nur das Sprechtempo bei beendetem Lotse geändert: gilt beim Start ohne Frage und wird festgehalten.
    @Test func rateChangedWhileClosedApplies() throws {
        let h = try home()
        var file = Settings()
        file.voice.tts = VoiceSettings.TTS(engine: .openAICompatible, url: "http://kokoro.local:8880")
        _ = launch(h, file: file, firstStart: true)
        file.voice.tts.rate = 1.8
        let (rules, pending, approved) = launch(h, file: file)
        #expect(pending == nil && rules.effective.voice.tts.rate == 1.8 && rules.effective.voice.tts.target == "http://kokoro.local:8880")
        #expect(approved.fields()?.voice.tts.rate == 1.8)
    }

    /// Andere Felder (Sprache, Modell der Spracherkennung) kommen immer aus der Datei.
    @Test func otherFieldsComeFromTheFile() throws {
        let h = try home()
        _ = launch(h, file: Settings(), firstStart: true)
        var file = Settings()
        file.language = "en-US"
        file.voice.stt.model = "large-v3"
        let (rules, pending, approved) = launch(h, file: file)
        #expect(pending == nil && rules.effective.language == "en-US" && rules.effective.voice.stt.model == "large-v3")
        #expect(approved.fields()?.voice.stt.model == "large-v3")
    }

    /// Ein Cloud-Modell, bei beendetem Lotse in settings.json gesetzt, wartet; ein anderes Ollama-Modell gilt sofort.
    @Test func cloudModelWrittenWhileClosedWaits() throws {
        let h = try home()
        _ = launch(h, file: Settings(), firstStart: true)
        var file = Settings()
        file.model = ModelSelection(provider: .openai, id: "gpt-6.2-sol")
        let (rules, pending, approved) = launch(h, file: file)
        #expect(rules.effective.model == Settings().model && pending?.cloudModel == file.model)
        #expect(approved.fields()?.model == Settings().model)
        file.model = .ollama("flint")
        let (after, none, _) = launch(h, file: file)
        #expect(none == nil && after.effective.model == .ollama("flint"))
    }

    /// Kopie von vor dem Cloud-Nachtrag (ohne `model`): ein Ollama-Modell aus der Datei gilt, ein Cloud-Modell wartet.
    @Test func copyWithoutModelKeepsOllamaFromTheFile() throws {
        var dict = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(ApprovedSettings.Fields(Settings()))) as? [String: Any])
        dict["model"] = nil
        let old = try JSONDecoder().decode(ApprovedSettings.Fields.self, from: JSONSerialization.data(withJSONObject: dict))
        #expect(old.model == nil)
        var file = Settings()
        file.model = .ollama("flint")
        #expect(old.applied(to: file).model == .ollama("flint"))
        file.model = ModelSelection(provider: .anthropic, id: "claude-haiku-5-5")
        #expect(old.applied(to: file).model == Settings().model)
    }

    /// Shell bei beendetem Lotse eingeschaltet: wartet; eine bestätigte Kopie von vor Paket B (ohne Feld) heißt „aus“.
    @Test func shellWrittenWhileClosedWaits() throws {
        let h = try home()
        _ = launch(h, file: Settings(), firstStart: true)
        var file = Settings()
        file.shell = true
        let (rules, pending, _) = launch(h, file: file)
        #expect(!rules.effective.shell && pending?.enablesShell == true)
        let old = try JSONDecoder().decode(ApprovedSettings.Fields.self, from: Data(#"{"approvals":{"level":"auto"},"skills":[],"disabledTools":[],"voice":{}}"#.utf8))
        #expect(old.applied(to: file).shell == false)
    }
}
