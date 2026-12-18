import Foundation
import Testing
@testable import LotseCore

@Suite struct NoticeSettingsTests {
    static func feed(_ server: String = "https://ntfy.example.com", topic: String = "lotse", enabled: Bool = true) -> Settings {
        var s = Settings()
        s.language = "de"
        s.notices.ntfy = NoticeSettings.Ntfy(enabled: enabled, server: server, topic: topic)
        return s
    }

    @Test func defaultsAndDecoding() throws {
        let d = NoticeSettings()
        #expect(d.agents.waiting && d.agents.done && d.notify.enabled && !d.ntfy.enabled && !d.speak)
        #expect(d.minPriority == 1 && d.sound == "Glass" && d.urgentSound == "Hero")
        let s = try Settings.decode(Data(#"{"notices":{"agents":{"done":false},"minPriority":9,"sound":"../../x","speak":true}}"#.utf8))
        #expect(s.notices.agents.waiting && !s.notices.agents.done && s.notices.minPriority == 5 && s.notices.sound == "" && s.notices.speak)
        // Alter Eintrag `herdr` (bis 2026-12-18) wird gelesen, `enabled` fällt weg.
        let old = try Settings.decode(Data(#"{"notices":{"herdr":{"enabled":false,"blocked":false}}}"#.utf8))
        #expect(old.notices.agents == NoticeSettings.Agents(waiting: false, done: true))
        let both = try Settings.decode(Data(#"{"notices":{"agents":{"done":false},"herdr":{"blocked":false}}}"#.utf8))
        #expect(both.notices.agents == NoticeSettings.Agents(waiting: true, done: false))
        #expect(!String(decoding: try JSONEncoder().encode(old.notices), as: UTF8.self).contains("herdr"))
        #expect(try Settings.decode(Data("{}".utf8)).notices == NoticeSettings())
        let round = try Settings.decode(JSONEncoder().encode(Self.feed()))
        #expect(round.notices == Self.feed().notices)
    }

    /// ntfy-Feed von außen eingeschaltet oder geändert: wartet wie ein Sprach-Endpunkt; Ausschalten gilt sofort.
    @Test func externalFeedWaits() throws {
        let rules = ApprovalRules(Self.feed(enabled: false))
        let pending = try #require(rules.applyExternal(Self.feed()))
        #expect(pending.noticeFeed == NoticeFeedChange(Self.feed().notices.ntfy) && pending.changes.isEmpty)
        #expect(rules.effective.notices.ntfy.enabled == false && rules.overlay(Self.feed()).notices.ntfy.enabled == false)
        #expect(pending.question == "settings.json wurde von außen geändert: Meldungen von ntfy „ntfy.example.com“ (Topic lotse) eingeschaltet. Übernehmen?")
        #expect(pending.detail(hasKey: { _ in false }).hasPrefix("+ ntfy-Meldungen von „ntfy.example.com“, Topic lotse (https;"))
        let confirmed = try #require(rules.confirm(pending, onto: Self.feed()))
        #expect(confirmed.notices.ntfy.target == "https://ntfy.example.com/lotse" && rules.effective.notices.ntfy.enabled)
        // Anderer Topic wartet wieder, Ausschalten gilt sofort.
        #expect(try #require(rules.applyExternal(Self.feed(topic: "andere"))).noticeFeed?.topic == "andere")
        #expect(rules.effective.notices.ntfy.topic == "lotse")
        #expect(rules.applyExternal(Self.feed(topic: "andere", enabled: false)) == nil)
        #expect(rules.pending == nil && !rules.effective.notices.ntfy.enabled)
    }

    /// Andere Meldungs-Schalter (Agenten, Töne) sind keine Lockerung.
    @Test func otherSwitchesApplyAtOnce() {
        let rules = ApprovalRules(Settings())
        var s = Settings()
        s.notices.agents.done = false
        s.notices.sound = "Ping"
        #expect(rules.applyExternal(s) == nil && rules.effective.notices.sound == "Ping")
    }

    /// Bei beendetem Lotse gesetzter Feed wartet; Kopie von vor dem Nachtrag (ohne `ntfy`) lässt ihn ebenfalls warten.
    @Test func feedWrittenWhileClosedWaits() throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-notices-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: d) }
        let h = LotseHome(root: d.resolvingSymlinksInPath())
        func launch(_ file: Settings, first: Bool = false) -> (ApprovalRules, PendingRelaxation?) {
            let state = ApprovedState.standard(h)
            let loaded = state.load(approveExisting: first)
            let approved = ApprovedSettings(state)
            let rules = ApprovalRules()
            rules.apply(approved.startBase(file: file, loaded: loaded))
            let pending = rules.applyExternal(file)
            approved.record(rules)
            return (rules, pending)
        }
        _ = launch(Self.feed(enabled: false), first: true)
        let (rules, pending) = launch(Self.feed())
        #expect(!rules.effective.notices.ntfy.enabled && pending?.noticeFeed != nil)

        var dict = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(ApprovedSettings.Fields(Self.feed()))) as? [String: Any])
        dict["ntfy"] = nil
        let old = try JSONDecoder().decode(ApprovedSettings.Fields.self, from: JSONSerialization.data(withJSONObject: dict))
        #expect(old.applied(to: Self.feed()).notices.ntfy == NoticeSettings.Ntfy())
    }
}
