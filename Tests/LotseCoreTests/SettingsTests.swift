import Foundation
import Testing
@testable import LotseCore

@Suite struct SettingsTests {
    func dec(_ s: String) throws -> Settings { try Settings.decode(Data(s.utf8)) }

    @Test func emptyObjectGivesDefaults() throws {
        let s = try dec("{}")
        #expect(s == Settings())
        #expect(s.model(for: .main) == "qwen4-128k")
        #expect(s.ollamaURL == URL(string: "http://127.0.0.1:11434"))
        #expect(s.think == "low" && s.keepAlive == "30m")
        #expect(s.pushToTalkKey == .rightOption && s.language == AppLanguage.preferred().rawValue)
        #expect(s.voice == VoiceSettings() && s.voice.tts.engine == .off && s.announceMs == 500)
        #expect(s.maxSteps == 25)
        #expect(s.trace == true)
        #expect(s.approvals == ApprovalSettings())
    }

    @Test func approvalsRoundTripAsReadableJSON() throws {
        var s = Settings()
        s.approvals = ApprovalSettings(level: .bypass, judge: .ollama("klein"))
        let data = try JSONEncoder().encode(s)
        let obj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let approvals = try #require(obj["approvals"] as? [String: Any])
        #expect(approvals["level"] as? String == "bypass")
        #expect(approvals["judge"] as? [String: String] == ["provider": "ollama", "id": "klein"])
        #expect(approvals["categories"] == nil)
        #expect(try Settings.decode(data) == s)
    }

    @Test func partialOrUnknownApprovalsFallBackToDefaults() throws {
        let s = try dec(#"{"approvals":{"categories":{"mcp":"announce","later":"ask"}}}"#)
        #expect(s.approvals == ApprovalSettings())
        #expect(try dec(#"{"approvals":{"level":"bypass"}}"#).approvals.level == .bypass)
        #expect(try dec(#"{"approvals":{"level":"ask","judge":{"provider":"ollama","id":""}}}"#).approvals == ApprovalSettings(level: .askAll))
        #expect(try dec(#"{"approvals":{"judge":{"provider":"anthropic","id":"claude-haiku-5-5"}}}"#).approvals == ApprovalSettings())
        #expect(try dec(#"{"approvals":{"judge":{"id":"klein"}}}"#).approvals.judge == .ollama("klein"))
        #expect(throws: SettingsError.self) { try dec(#"{"approvals":{"level":"chaos"}}"#) }
    }

    /// Die alten Stufen laden als Modi: „Normal“ wird „Auto“, „Ohne Rückfragen“ und „Uneingeschränkt“ werden „Bypass“.
    @Test func oldLevelsLoadAsModes() throws {
        #expect(try dec(#"{"approvals":{"level":"normal","categories":{"mcp":"announce"}}}"#).approvals.level == .auto)
        let s = try dec(#"{"approvals":{"level":"unrestricted","categories":{"mcp":"announce"}}}"#)
        #expect(try s.approvals.level == .bypass && dec(#"{"approvals":{"level":"noQuestions"}}"#).approvals.level == .bypass)
        #expect(ApprovalLevel.allCases == [.askAll, .auto, .bypass])
        let obj = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
        #expect((obj["approvals"] as? [String: Any])?["level"] as? String == "bypass")
    }

    /// Von außen auf eine alte Stufe gesetzt, lockert das wie „Bypass“ und braucht die Bestätigung.
    @Test func externalOldUnrestrictedStillNeedsConfirmation() throws {
        let rules = ApprovalRules(Settings())
        let pending = try #require(rules.applyExternal(try dec(#"{"approvals":{"level":"unrestricted"}}"#)))
        #expect(pending.changes == ["Modus „Bypass“"])
        #expect(rules.level == .auto)
    }

    /// settings.json aus der Zeit der Bildschirmbedienung: entfernte Kategorien und Schlüssel werden übergangen, nicht mehr
    /// geschrieben; der Rest gilt weiter.
    @Test func oldScreenControlSettingsStillLoad() throws {
        let old = #"""
            {"approvals":{"level":"noQuestions","categories":{"dangerWords":"announce","enter":"announce","shortcuts":"ask",
            "drag":"announce","mcp":"announce","openURL":"ask","memory":"announce"}},
            "dangerWords":["archivieren"],"overlaySeconds":9,"announceMs":300,"maxSteps":7}
            """#
        let s = try dec(old)
        #expect(s.approvals.level == .bypass && s.announceMs == 300 && s.maxSteps == 7)
        let obj = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
        #expect(obj["dangerWords"] == nil && obj["overlaySeconds"] == nil)
        #expect((obj["approvals"] as? [String: Any])?["categories"] == nil)
    }

    /// Standard für neue Einstellungen ist Nachdenken „Niedrig“; ein gespeicherter Wert bleibt, wie er ist.
    @Test func explicitThinkIsKept() throws {
        #expect(try dec(#"{"think":"false"}"#).think == "false")
        #expect(try dec(#"{"think":"high"}"#).think == "high")
        #expect(try dec(#"{"keepAlive":"5m"}"#).think == "low")
    }

    /// Seit V2 Aufgabe 5 sind die eigenen Anweisungen `instructions.md`; ein alter Schlüssel lädt noch, wird aber nicht geschrieben.
    @Test func oldCustomInstructionsKeyIsIgnored() throws {
        let s = try dec(#"{"customInstructions":"Sprich mich mit Rafa an.","maxSteps":7}"#)
        #expect(s.maxSteps == 7)
        let obj = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
        #expect(obj["customInstructions"] == nil)
    }

    @Test func oldIdleResetKeyStillLoadsButIsNoLongerWritten() throws {
        let s = try dec(#"{"conversationIdleMinutes":10,"maxSteps":7}"#)
        #expect(s.maxSteps == 7)
        let obj = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
        #expect(obj["conversationIdleMinutes"] == nil && obj["maxSteps"] as? Int == 7)
    }

    /// Vor dem Cloud-Nachtrag stand das Modell in `models.main` und war immer ein Ollama-Modell; geschrieben wird `model`.
    @Test func legacyModelsLoadAsOllama() throws {
        let s = try dec(#"{"models":{"main":"x","grounding":"y"}}"#)
        #expect(s.model == .ollama("x") && s.model(for: .main) == "x")
        let obj = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
        #expect(obj["models"] == nil)
        #expect(obj["model"] as? [String: String] == ["provider": "ollama", "id": "x"])
        #expect(try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s)) == s)
    }

    @Test func emptyModelsFallBack() throws {
        #expect(try dec(#"{"models":{}}"#).model(for: .main) == "qwen4-128k")
        #expect(try dec("{}").model == .ollama("qwen4-128k"))
    }

    @Test func cloudModelIsQualified() throws {
        let s = try dec(#"{"model":{"provider":"anthropic","id":"claude-haiku-5-5"}}"#)
        #expect(s.model == ModelSelection(provider: .anthropic, id: "claude-haiku-5-5"))
        #expect(s.model(for: .main) == "anthropic/claude-haiku-5-5")
        #expect(try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s)) == s)
    }

    /// Unbekannter Anbieter: strenger Standard (Ollama), nichts geht hinaus.
    @Test func unknownProviderFallsBackToOllama() throws {
        #expect(try dec(#"{"model":{"provider":"acme","id":"x"}}"#).model == .ollama("qwen4-128k"))
        #expect(try dec(#"{"model":{"provider":"openai"}}"#).model == ModelSelection(provider: .openai, id: "gpt-6.2-sol"))
    }

    @Test func invalidCloudModelIDIsRejected() {
        for id in ["../x", "a b", "-x", String(repeating: "a", count: 101)] {
            #expect(throws: SettingsError.self) { try dec(#"{"model":{"provider":"google","id":"\#(id)"}}"#) }
        }
    }

    @Test func modelSelectionParsesPrefixes() {
        #expect(ModelSelection.parse("qwen4-128k") == .ollama("qwen4-128k"))
        #expect(ModelSelection.parse("hf.co/user/model:Q4") == .ollama("hf.co/user/model:Q4"))
        #expect(ModelSelection.parse("ollama/x") == .ollama("ollama/x"))
        #expect(ModelSelection.parse("openai/gpt-6.2-sol") == ModelSelection(provider: .openai, id: "gpt-6.2-sol"))
        #expect(ModelSelection.parse("google/gemini-4-neon").qualified == "google/gemini-4-neon")
    }

    @Test func onlyLoopbackAllowed() throws {
        for url in ["http://192.168.1.5:11434", "https://example.com"] {
            #expect(throws: SettingsError.ollamaNotLoopback(url)) { try dec(#"{"ollamaURL":"\#(url)"}"#) }
        }
        for url in ["http://localhost:11434", "http://[::1]:11434"] {
            #expect(try dec(#"{"ollamaURL":"\#(url)"}"#).ollamaURL.absoluteString == url)
        }
    }

    @Test func thinkValue() throws {
        var s = Settings()
        s.think = "false"; #expect(s.thinkValue == .bool(false))
        s.think = "true"; #expect(s.thinkValue == .bool(true))
        s.think = "low"; #expect(s.thinkValue == .string("low"))
    }

    @Test func storeCreatesFileAndKeepsLastGoodOnBadJSON() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("sub/settings.json")
        let store = SettingsStore(fileURL: file)
        #expect(await store.load() == Settings())
        #expect(FileManager.default.fileExists(atPath: file.path))

        var s = Settings(); s.maxSteps = 7
        try await store.save(s)
        try Data("{ nope".utf8).write(to: file)
        #expect(await store.load().maxSteps == 7)
        #expect(await store.lastError != nil)

        try await store.save(s)
        #expect(await store.lastError == nil)
        #expect(await store.load().maxSteps == 7)
    }

    @Test func saveRejectsNonLoopback() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SettingsStore(fileURL: dir.appendingPathComponent("settings.json"))
        var s = Settings(); s.ollamaURL = URL(string: "https://example.com")!
        await #expect(throws: SettingsError.self) { try await store.save(s) }
    }

    /// Eigene Schreibvorgänge erkennt der Store am Wert: der ConfigWatcher-Reload danach ist kein Eingriff von außen.
    @Test func storeRecognizesItsOwnWrite() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("settings.json")
        let store = SettingsStore(fileURL: file)
        var s = Settings(); s.maxSteps = 7
        try await store.save(s)
        #expect(await store.reload() == (s, true))
        try Data(#"{"maxSteps":7,"approvals":{"level":"noQuestions"}}"#.utf8).write(to: file)
        let external = await store.reload()
        #expect(external.settings.approvals.level == .bypass && !external.ownWrite)
        try Data(#"{"maxSteps": 7}"#.utf8).write(to: file)  // gleicher Wert, andere Schreibweise
        #expect(await store.reload().ownWrite)
    }

    /// Eine fremde Ollama-Adresse von außen wird nie wirksam (nur lokal): die Datei gilt als ungültig, der letzte Stand bleibt.
    @Test func externalNonLoopbackNeverApplies() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("settings.json")
        let store = SettingsStore(fileURL: file)
        await store.load()
        try Data(#"{"ollamaURL":"http://10.0.0.5:11434"}"#.utf8).write(to: file)
        #expect(await store.load().ollamaURL.host == "127.0.0.1")
        #expect(await store.lastError != nil)
    }
}
