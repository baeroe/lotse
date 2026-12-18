import Foundation
import LotseCore
import Testing
@testable import LotseMac

/// Reiter „Meldungen“: Speichern über `SettingsViewModel` in einen Temp-Ordner, Schlüsselbund als Attrappe.
@Suite struct NoticesViewModelTests {
    final class Secrets: SecretStoring, @unchecked Sendable {
        var store: [String: String] = [:]
        func names() -> [String] { store.keys.sorted() }
        func set(_ name: String, value: String) throws { store[name] = value }
        func delete(_ name: String) throws { store[name] = nil }
    }

    func make(played: @escaping (String) -> Void = { _ in }) -> (NoticesViewModel, Secrets, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-notices-\(UUID().uuidString)", isDirectory: true)
        let file = dir.appendingPathComponent("settings.json")
        let settings = SettingsViewModel(store: SettingsStore(fileURL: file), llm: StubLLM(models: []))
        let secrets = Secrets()
        return (NoticesViewModel(settings: settings, secrets: secrets, sounds: { ["Glass", "Hero"] }, play: played), secrets, dir)
    }

    @Test func savesSwitchesAndSounds() async throws {
        var played: [String] = []
        let (m, _, dir) = make { played.append($0) }
        defer { try? FileManager.default.removeItem(at: dir) }
        await m.reload()
        #expect(m.soundChoices == ["Glass", "Hero"])
        await m.update { $0.herdr.done = false }
        await m.setSound("Hero", urgent: false)
        await m.setSound("../x", urgent: true)
        #expect(!m.notices.herdr.done && m.notices.sound == "Hero" && m.notices.urgentSound == "")
        #expect(played == ["Hero"])
        let saved = try Settings.decode(Data(contentsOf: dir.appendingPathComponent("settings.json")))
        #expect(saved.notices.sound == "Hero" && !saved.notices.herdr.done)
    }

    @Test func ntfyServerAndTopicAreChecked() async {
        let (m, _, dir) = make()
        defer { try? FileManager.default.removeItem(at: dir) }
        await m.setNtfy(server: "http://ntfy.example.com", topic: "lotse")
        #expect(m.ntfyError == "http nur im eigenen Netz, sonst https." && m.notices.ntfy.server.isEmpty)
        await m.setNtfy(server: "https://ntfy.example.com", topic: "a/b")
        #expect(m.ntfyError?.hasPrefix("Topic:") == true)
        await m.setNtfy(server: "https://ntfy.example.com", topic: "lotse")
        #expect(m.ntfyError == nil && m.notices.ntfy.server == "https://ntfy.example.com" && m.notices.ntfy.topic == "lotse")
        await m.update { $0.ntfy.enabled = true }
        #expect(!m.ntfyIncomplete && m.notices.ntfy.target == "https://ntfy.example.com/lotse")
    }

    @Test func tokenGoesToTheKeychain() {
        let (m, secrets, _) = make()
        m.setToken("  tk_x  ")
        #expect(m.hasToken && secrets.store[NtfyFeed.tokenName] == "tk_x")
        m.deleteToken()
        #expect(!m.hasToken && secrets.store.isEmpty)
    }

    /// Hooks nur in einem Temp-Home, nie im echten.
    @Test func hooksAndSessionSwitches() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-agents-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let home = dir.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        let installer = HookInstaller(home: home, backups: dir.appendingPathComponent("backups"), lotse: "/x/Lotse")
        let settings = SettingsViewModel(store: SettingsStore(fileURL: dir.appendingPathComponent("settings.json")), llm: StubLLM(models: []))
        let m = NoticesViewModel(settings: settings, secrets: Secrets(), sounds: { [] }, play: { _ in }, hooks: installer, sessionCount: { 2 })
        await m.reload()
        #expect(m.hookStates.map(\.agent) == [.claude] && m.hookStates.first?.status == .off && m.knownSessions == 2)
        m.changeHooks(.claude, install: true)
        #expect(m.hookStates.first?.status == .on && m.hookMessage == "Claude Code: Hooks eingerichtet." && m.hookError == nil)
        m.changeHooks(.codex, install: true)
        #expect(m.hookError?.hasPrefix("Codex: ") == true)
        m.changeHooks(.claude, install: false)
        #expect(m.hookStates.first?.status == .off)
        await m.updateSessions { $0.pills = false }
        let saved = try Settings.decode(Data(contentsOf: dir.appendingPathComponent("settings.json")))
        #expect(!saved.sessions.pills && saved.sessions.processes)
    }
}
