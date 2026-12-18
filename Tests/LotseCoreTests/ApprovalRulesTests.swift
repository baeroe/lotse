import Foundation
import Testing
@testable import LotseCore

/// Lockern nur nach Bestätigung, verschärfen sofort (Gedächtnis/Verlauf-Design, Abschnitt 6).
@Suite struct ApprovalRulesTests {
    /// Standard der Tests: „Alles fragen“ (der strengste Modus), damit Auto und Bypass Lockerungen sind.
    func approvals(_ level: ApprovalLevel = .askAll, judge: String? = nil) -> ApprovalSettings {
        ApprovalSettings(level: level, judge: judge.map(ModelSelection.ollama))
    }

    func settings(_ level: ApprovalLevel = .askAll, judge: String? = nil) -> Settings {
        var s = Settings()
        s.approvals = approvals(level, judge: judge)
        return s
    }

    @Test func relaxesWhenTheModeLoosensOrTheJudgeChanges() {
        #expect(approvals(.auto).relaxes(from: approvals()))
        #expect(approvals(.bypass).relaxes(from: approvals(.auto)))
        #expect(!approvals(.askAll).relaxes(from: approvals(.bypass)))
        #expect(!approvals(.auto).relaxes(from: approvals(.bypass)))
        #expect(approvals(judge: "klein").relaxes(from: approvals()))
        #expect(approvals().relaxes(from: approvals(judge: "klein")))
        #expect(!approvals(judge: "klein").relaxes(from: approvals(judge: "klein")))
        #expect(!approvals().relaxes(from: approvals()))
    }

    @Test func strictestPerAxis() {
        let s = ApprovalSettings.strictest(approvals(.bypass, judge: "klein"), approvals(.auto, judge: "gross"))
        #expect(s == approvals(.auto, judge: "gross"))  // strengerer Modus, Prüfer aus dem bestätigten Stand (zweites Argument)
        #expect(ApprovalSettings.strictest(approvals(.askAll), approvals(.bypass)).level == .askAll)
    }

    @Test func relaxationsAreNamedInGerman() {
        #expect(settings().approvalRelaxations(from: settings()).isEmpty)
        #expect(settings(.bypass).approvalRelaxations(from: settings()) == ["Modus „Bypass“"])
        #expect(settings(judge: "klein").approvalRelaxations(from: settings()) == ["Prüfer-Modell „klein“"])
        #expect(settings().approvalRelaxations(from: settings(judge: "klein")) == ["Prüfer-Modell „wie das Hauptmodell“"])
        #expect(settings(.askAll).approvalRelaxations(from: settings(.bypass)).isEmpty)
    }

    @Test func strictestKeepsOtherFields() {
        var new = settings(.bypass, judge: "klein")
        new.maxSteps = 9
        let s = new.strictestApprovals(with: settings())
        #expect(s.maxSteps == 9 && s.approvals == approvals())
    }

    @Test func applyIsTrustedAndChangesPolicyAtOnce() {
        let rules = ApprovalRules(settings(.bypass))
        #expect(rules.level == .bypass)
        #expect(rules.policy.risk(for: ActionDescription(kind: .mcp, summary: "s"), tainted: false) == .announce)
        rules.apply(settings())
        #expect(rules.level == .askAll)
        #expect(rules.policy.risk(for: ActionDescription(kind: .mcp, summary: "s"), tainted: false) == .confirm(reason: "MCP-Tool ohne Freigabe"))
        rules.apply(settings(.auto))
        #expect(rules.policy.risk(for: ActionDescription(kind: .mcp, summary: "s"), tainted: false) == .judge)
    }

    @Test func externalTighteningAppliesAtOnce() {
        let rules = ApprovalRules(settings(.bypass, judge: "klein"))
        #expect(rules.applyExternal(settings(.auto, judge: "klein")) == nil)
        #expect(rules.level == .auto && rules.effective.approvals == approvals(.auto, judge: "klein"))
    }

    @Test func externalRelaxationKeepsStrictestUntilConfirmed() throws {
        let rules = ApprovalRules(settings())
        var new = settings(.bypass, judge: "klein")
        new.maxSteps = 9
        let pending = try #require(rules.applyExternal(new))
        #expect(pending.changes == ["Modus „Bypass“", "Prüfer-Modell „klein“"])
        #expect(pending.requested == new)
        #expect(pending.strict.maxSteps == 9 && pending.strict.approvals == approvals())
        #expect(rules.level == .askAll && rules.effective == pending.strict)
        // Das zurückgeschriebene Strengste kommt über den Watcher wieder an: keine neue Frage.
        #expect(rules.applyExternal(pending.strict) == nil)
    }

    /// Ein von außen geändertes Prüfer-Modell wartet; bis dahin prüft das bestätigte.
    @Test func externalJudgeChangeWaits() throws {
        let rules = ApprovalRules(settings(.auto))
        let pending = try #require(rules.applyExternal(settings(.auto, judge: "winzig")))
        #expect(rules.policy.judgeModel == nil && pending.changes == ["Prüfer-Modell „winzig“"])
        let confirmed = try #require(rules.confirm(pending, onto: Settings()))
        #expect(confirmed.approvals == approvals(.auto, judge: "winzig") && rules.policy.judgeModel == .ollama("winzig"))
    }

    @Test func overlayReplacesOnlyApprovalFields() {
        let rules = ApprovalRules(settings(.bypass, judge: "klein"))
        var file = settings(.bypass)
        file.maxSteps = 9
        let s = rules.overlay(file)
        #expect(s.maxSteps == 9 && s.approvals == approvals(.bypass, judge: "klein"))
    }

    @Test func questionListsChanges() {
        func q(_ changes: [String]) -> String { PendingRelaxation(strict: Settings(), requested: Settings(), changes: changes).question }
        #expect(q(["Modus „Bypass“"]) == "settings.json wurde von außen geändert: Modus „Bypass“ lockert die Rückfragen. Übernehmen?")
        #expect(q(["A", "B", "C"]) == "settings.json wurde von außen geändert: A, B und C lockert die Rückfragen. Übernehmen?")
    }

    // MARK: Offene Frage (Runde 2)

    @Test func pendingStaysWhileApprovalsUnchanged() throws {
        let rules = ApprovalRules(settings())
        let pending = try #require(rules.applyExternal(settings(.bypass)))
        #expect(rules.pending == pending)
        var other = pending.strict
        other.maxSteps = 3  // z. B. Modell oder Schritte von Hand geändert
        #expect(rules.applyExternal(other) == nil)
        #expect(rules.pending == pending && rules.effective.maxSteps == 3)
    }

    /// Eine weitere Lockerung ersetzt die offene Frage; bewertet gegen den wirksamen (strengen) Stand.
    @Test func anotherRelaxationReplacesPending() throws {
        let rules = ApprovalRules(settings())
        _ = try #require(rules.applyExternal(settings(.bypass)))
        let second = try #require(rules.applyExternal(settings(judge: "klein")))
        #expect(rules.pending == second)
        #expect(second.changes == ["Prüfer-Modell „klein“"])
        #expect(rules.level == .askAll && rules.effective.approvals == approvals())
    }

    /// Verschärfen während der offenen Frage gilt sofort; die alte Frage ist überholt.
    @Test func tighteningClearsPending() throws {
        let rules = ApprovalRules(settings(.auto))
        _ = try #require(rules.applyExternal(settings(.bypass)))
        #expect(rules.applyExternal(settings()) == nil)
        #expect(rules.pending == nil && rules.effective.approvals == approvals())
    }

    @Test func confirmAppliesRequestedOntoBase() throws {
        let rules = ApprovalRules(settings())
        let pending = try #require(rules.applyExternal(settings(.bypass)))
        var base = pending.strict
        base.maxSteps = 4
        let confirmed = try #require(rules.confirm(pending, onto: base))
        #expect(confirmed.maxSteps == 4 && confirmed.approvals.level == .bypass)
        #expect(rules.effective == confirmed && rules.pending == nil)
        #expect(rules.confirm(pending, onto: base) == nil)  // nur einmal
    }

    @Test func confirmOfReplacedQuestionDoesNothing() throws {
        let rules = ApprovalRules(settings())
        let first = try #require(rules.applyExternal(settings(.bypass)))
        _ = try #require(rules.applyExternal(settings(.bypass, judge: "klein")))
        #expect(rules.confirm(first, onto: Settings()) == nil)
        #expect(rules.level == .askAll)
    }

    @Test func rejectKeepsStrict() throws {
        let rules = ApprovalRules(settings())
        _ = try #require(rules.applyExternal(settings(.bypass)))
        rules.reject()
        #expect(rules.pending == nil && rules.level == .askAll)
    }

    /// Speichern aus dem Reiter: eine noch nicht geladene Verschärfung auf der Platte bleibt, eine Lockerung dort nicht.
    @Test func mergeForSaveKeepsDiskTighteningOnly() {
        let rules = ApprovalRules(settings(.bypass, judge: "klein"))
        var disk = settings(.auto, judge: "gross")
        disk.maxSteps = 7
        let merged = rules.mergedForSave(disk)
        #expect(merged.maxSteps == 7 && merged.approvals == approvals(.auto, judge: "klein"))
    }

    // MARK: Übernehmen nach Änderungen im Reiter (Runde 3)

    /// Was der Reiter während der offenen Frage verschärft hat, bleibt beim Übernehmen erhalten (je Achse).
    @Test func confirmKeepsTabTighteningSincePending() throws {
        let rules = ApprovalRules(settings(.auto))
        _ = try #require(rules.applyExternal(settings(.bypass, judge: "klein")))
        rules.apply(settings(.askAll))  // Reiter: strenger gestellt
        let pending = try #require(rules.pending)
        #expect(pending.changes == ["Prüfer-Modell „klein“"])
        let confirmed = try #require(rules.confirm(pending, onto: Settings()))
        #expect(confirmed.approvals == approvals(.askAll, judge: "klein"))
    }

    /// Stellt der Nutzer im Reiter selbst um, was die Frage betraf, bleibt nichts zu lockern: die Frage entfällt.
    @Test func tabChangeCoveringTheRequestClearsPending() throws {
        let rules = ApprovalRules(settings())
        _ = try #require(rules.applyExternal(settings(.bypass)))
        rules.apply(settings(.bypass))
        #expect(rules.pending == nil && rules.level == .bypass)
    }

    /// Die eigenen Anweisungen sind seit V2 Aufgabe 5 `instructions.md` (bestätigter Stand); im Reiter „Änderungen“ steht je Lockerung eine Zeile.
    @Test func detailListsEveryRelaxation() throws {
        var s = settings(.bypass)
        s.skills = ["ti\u{202E}cket"]
        let pending = try #require(ApprovalRules(settings()).applyExternal(s))
        #expect(pending.detail(hasKey: { _ in false }) == "+ Modus „Bypass“\n+ Skill „ti⍰cket“ einschalten")
    }

    // MARK: Cloud-Modell

    func with(_ m: ModelSelection, _ base: Settings = Settings()) -> Settings {
        var s = base
        s.model = m
        return s
    }

    static let haiku = ModelSelection(provider: .anthropic, id: "claude-haiku-5-5")

    /// Von außen eingeschaltet: bis „Übernehmen“ gilt Ollama; Frage und Fensterzeile nennen Anbieter und Modell.
    @Test func externalCloudModelWaitsForConfirmation() throws {
        let rules = ApprovalRules(Settings())
        let pending = try #require(rules.applyExternal(with(Self.haiku)))
        #expect(pending.cloudModel == Self.haiku && pending.changes.isEmpty)
        #expect(rules.effective.model == Settings().model && rules.overlay(with(Self.haiku)).model == Settings().model)
        #expect(pending.question.contains("„claude-haiku-5-5“ von Anthropic"))
        #expect(pending.detail(hasKey: { _ in false }).hasPrefix("+ Cloud-Modell Anthropic · claude-haiku-5-5 ("))
        let confirmed = try #require(rules.confirm(pending, onto: with(Self.haiku)))
        #expect(confirmed.model == Self.haiku && rules.effective.model == Self.haiku)
    }

    /// Anbieter oder Modell eines Cloud-Modells von außen wechseln wartet ebenso; der bisherige gilt weiter.
    @Test func externalCloudSwitchWaits() throws {
        let rules = ApprovalRules(with(Self.haiku))
        let sonnet = ModelSelection(provider: .anthropic, id: "claude-sonnet-5-5")
        #expect(try #require(rules.applyExternal(with(sonnet))).cloudModel == sonnet)
        #expect(rules.effective.model == Self.haiku)
        let gemini = ModelSelection(provider: .google, id: "gemini-4-hydrogen")
        #expect(try #require(rules.applyExternal(with(gemini))).cloudModel == gemini)
        #expect(rules.effective.model == Self.haiku)
    }

    /// Zurück zu Ollama (oder ein anderes Ollama-Modell) gilt sofort und erledigt eine offene Cloud-Frage.
    @Test func backToOllamaAppliesAtOnce() throws {
        let rules = ApprovalRules(with(Self.haiku))
        #expect(rules.applyExternal(with(.ollama("flint"))) == nil)
        #expect(rules.effective.model == .ollama("flint"))
        _ = try #require(rules.applyExternal(with(Self.haiku)))
        #expect(rules.applyExternal(with(.ollama("qwen4-128k"))) == nil)
        #expect(rules.pending == nil && rules.effective.model == .ollama("qwen4-128k"))
    }

    /// Im Reiter gesetzt gilt als bestätigt; das Speichern behält eine wartende Cloud-Wahl von außen nicht.
    @Test func tabCloudModelIsConfirmed() throws {
        let rules = ApprovalRules(Settings())
        rules.apply(with(Self.haiku))
        #expect(rules.effective.model == Self.haiku && rules.applyExternal(with(Self.haiku)) == nil)
        let gpt = ModelSelection(provider: .openai, id: "gpt-6.2-sol")
        _ = try #require(rules.applyExternal(with(gpt)))
        #expect(rules.mergedForSave(with(gpt)).model == Self.haiku)
    }

    /// Die Shell von außen einschalten wartet auf „Übernehmen“, ausschalten gilt sofort (B2).
    @Test func externalShellWaitsAndOffAppliesAtOnce() throws {
        let rules = ApprovalRules(Settings())
        var on = Settings()
        on.shell = true
        let p = try #require(rules.applyExternal(on))
        #expect(p.enablesShell && !rules.effective.shell && p.strict.shell == false)
        #expect(p.question.contains(L("Shell eingeschaltet")) && p.detail(hasKey: { _ in false }).contains(L("Shell einschalten (Befehle in der Sandbox)")))
        let confirmed = try #require(rules.confirm(p, onto: on))
        #expect(confirmed.shell && rules.effective.shell)
        #expect(rules.applyExternal(Settings()) == nil && !rules.effective.shell)
        #expect(rules.overlay(on).shell == false)
    }
}
