import Foundation
import os

extension ApprovalLevel {
    /// Reihenfolge von streng nach locker: Alles fragen < Auto < Bypass.
    var rank: Int {
        switch self {
        case .askAll: 0
        case .auto: 1
        case .bypass: 2
        }
    }
}

extension ApprovalSettings {
    /// Lockert gegenüber `old`: lockererer Modus oder ein anderes Prüfer-Modell (ein schwaches Modell winkt alles durch).
    public func relaxes(from old: ApprovalSettings) -> Bool {
        level.rank > old.level.rank || judge != old.judge
    }

    /// Je Achse der strengere Wert: strengerer Modus; beim Prüfer-Modell gilt `b` (der bestätigte Stand), wenn sie sich
    /// unterscheiden (es gibt keine Reihenfolge zwischen Modellen).
    public static func strictest(_ a: ApprovalSettings, _ b: ApprovalSettings) -> ApprovalSettings {
        ApprovalSettings(level: a.level.rank <= b.level.rank ? a.level : b.level, judge: b.judge)
    }
}

extension Settings {
    /// Was `self` gegenüber `old` an Rückfragen lockert, für den Dialog; leer, wenn nichts.
    public func approvalRelaxations(from old: Settings) -> [String] {
        var out: [String] = []
        if approvals.level.rank > old.approvals.level.rank { out.append(L("Modus „%@“", approvals.level.title)) }
        if approvals.judge != old.approvals.judge {
            out.append(L("Prüfer-Modell „%@“", approvals.judge.map { ChangeText.visible($0.qualified) } ?? L("wie das Hauptmodell")))
        }
        return out
    }

    /// Skills, die `self` gegenüber `old` neu einschaltet (Reihenfolge von `self`, ohne Doppel).
    public func addedSkills(from old: Settings) -> [String] {
        var seen = Set(old.skills)
        return skills.filter { seen.insert($0).inserted }
    }

    /// Eigene Tools, die `self` gegenüber `old` wieder einschaltet (in `old` abgeschaltet, in `self` nicht), sortiert.
    public func enabledTools(from old: Settings) -> [String] {
        Set(old.disabledTools).subtracting(disabledTools).sorted()
    }

    /// Schaltet `self` gegenüber `old` die Shell ein? (Sie führt Befehle aus, wie ein eigenes Tool.)
    public func enablesShell(from old: Settings) -> Bool { shell && !old.shell }

    /// Ein Cloud-Modell, das `self` gegenüber `old` einschaltet oder wechselt (Anbieter oder ID): dann gehen Prompt, Gedächtnis,
    /// Kontext, Screenshots und Werkzeug-Ergebnisse an einen anderen Anbieter. Zurück zu Ollama lockert nichts.
    public func newCloudModel(from old: Settings) -> ModelSelection? {
        model.provider.isCloud && model != old.model ? model : nil
    }

    /// Braucht gegenüber `old` eine Bestätigung: lockert die Rückfragen, schaltet Skills zu (ihr Text steht im Prompt wie
    /// eigene Anweisungen), eigene Tools wieder ein (sie führen Code aus) oder setzt einen Sprach-Endpunkt (Aufnahme bzw.
    /// Antworttext gingen an einen anderen Server). Ausschalten gilt sofort. Die eigenen
    /// Anweisungen sind seit V2 Aufgabe 5 die Datei `instructions.md` und laufen über den bestätigten Stand (`ApprovedState`).
    func needsConfirmation(from old: Settings) -> Bool {
        !approvalRelaxations(from: old).isEmpty || !addedSkills(from: old).isEmpty || !enabledTools(from: old).isEmpty
            || enablesShell(from: old) || !newVoiceEndpoints(from: old).isEmpty || newCloudModel(from: old) != nil || newNoticeFeed(from: old) != nil
    }

    func hasSameApprovals(as other: Settings) -> Bool {
        approvals == other.approvals && skills == other.skills && Set(disabledTools) == Set(other.disabledTools) && shell == other.shell
            && voice.stt.target == other.voice.stt.target && voice.tts.target == other.voice.tts.target && model == other.model
            && notices.ntfy.target == other.notices.ntfy.target
    }

    /// `self` mit den strengeren Rückfrage-Werten aus `self` und `old`, nur den Skills, die in beiden eingeschaltet sind, und
    /// den Tools, die in einem von beiden abgeschaltet sind; setzt `self` einen neuen Sprach-Endpunkt, gilt dafür die ganze
    /// Spracherkennung bzw. das Vorlesen aus `old` (außer dem Sprechtempo); ein neues Cloud-Modell weicht dem Modell aus `old`.
    /// Alle anderen Felder bleiben aus `self`.
    public func strictestApprovals(with old: Settings) -> Settings {
        var s = self
        s.approvals = .strictest(approvals, old.approvals)
        s.skills = skills.filter { old.skills.contains($0) }
        s.disabledTools = disabledTools + old.disabledTools.filter { !disabledTools.contains($0) }
        s.shell = shell && old.shell
        let endpoints = newVoiceEndpoints(from: old).map(\.kind)
        if endpoints.contains(.stt) { s.voice.stt = old.voice.stt }
        if endpoints.contains(.tts) {
            s.voice.tts = old.voice.tts
            s.voice.tts.rate = voice.tts.rate // Sprechtempo lockert nichts: gilt auch, solange der Endpunkt wartet
        }
        if newCloudModel(from: old) != nil { s.model = old.model }
        if newNoticeFeed(from: old) != nil { s.notices.ntfy = old.notices.ntfy }
        return s
    }
}

/// Eine von außen gelockerte settings.json (Rückfragen, zugeschaltete Skills, wieder eingeschaltete Tools, Sprach-Endpunkte,
/// Cloud-Modell), die erst nach Bestätigung gilt.
public struct PendingRelaxation: Equatable, Sendable {
    /// Gilt bis zur Antwort und steht wieder in der Datei.
    public let strict: Settings
    /// Was in der Datei stand.
    public let requested: Settings
    /// Was es an Rückfragen lockert, auf Deutsch.
    public let changes: [String]

    public init(strict: Settings, requested: Settings, changes: [String]) {
        self.strict = strict; self.requested = requested; self.changes = changes
    }

    /// Die angefragte Lockerung auf den wirksamen Stand `e` gesetzt: je Achse, die sich seit `strict` nicht geändert hat,
    /// der angefragte Wert; was seitdem (im Reiter) geändert wurde, bleibt.
    func relaxed(onto e: Settings) -> Settings {
        var s = e
        if e.approvals.level == strict.approvals.level { s.approvals.level = requested.approvals.level }
        if e.approvals.judge == strict.approvals.judge { s.approvals.judge = requested.approvals.judge }
        for name in addedSkills where !s.skills.contains(name) { s.skills.append(name) }
        let enabled = Set(enabledTools)
        s.disabledTools.removeAll { enabled.contains($0) }
        if enablesShell, e.shell == strict.shell { s.shell = requested.shell }
        let endpoints = voiceEndpoints.map(\.kind)
        if endpoints.contains(.stt), e.voice.stt == strict.voice.stt { s.voice.stt = requested.voice.stt }
        if endpoints.contains(.tts), e.voice.tts == strict.voice.tts { s.voice.tts = requested.voice.tts }
        if cloudModel != nil, e.model == strict.model { s.model = requested.model }
        if noticeFeed != nil, e.notices.ntfy == strict.notices.ntfy { s.notices.ntfy = requested.notices.ntfy }
        return s
    }

    /// ntfy-Feed, den die Datei einschalten oder ändern will.
    public var noticeFeed: NoticeFeedChange? { requested.newNoticeFeed(from: strict) }

    /// Cloud-Modell, das die Datei einschalten oder wechseln will.
    public var cloudModel: ModelSelection? { requested.newCloudModel(from: strict) }

    /// Sprach-Endpunkte, die die Datei setzen will.
    public var voiceEndpoints: [VoiceEndpointChange] { requested.newVoiceEndpoints(from: strict) }

    /// Skills, die die Datei zuschalten will.
    public var addedSkills: [String] { requested.addedSkills(from: strict) }
    /// Eigene Tools, die die Datei wieder einschalten will.
    public var enabledTools: [String] { requested.enabledTools(from: strict) }
    /// Die Datei will die Shell einschalten.
    public var enablesShell: Bool { requested.enablesShell(from: strict) }

    private static func shown(_ name: String) -> String { ChangeText.visible(String(name.prefix(SkillCatalog.maxNameLength))) }

    /// Für das Fenster: je Änderung eine Zeile (die Frage nennt schon alles, das Fenster zeigt sie zusätzlich als Liste).
    /// `hasKey`: steht für diese Art ein API-Schlüssel im Schlüsselbund (die App schaut nach)?
    public func detail(hasKey: (VoiceEndpointChange.Kind) -> Bool) -> String {
        (changes + addedSkills.map { L("Skill „%@“ einschalten", Self.shown($0)) } + enabledTools.map { L("Tool „%@“ einschalten", Self.shown($0)) }
            + (enablesShell ? [L("Shell einschalten (Befehle in der Sandbox)")] : [])
            + voiceEndpoints.map { ApprovalTexts.voiceEndpointDetail($0, hasKey: hasKey($0.kind)) }
            + (cloudModel.map { [ApprovalTexts.cloudModelDetail($0)] } ?? [])
            + (noticeFeed.map { [ApprovalTexts.noticeFeedDetail($0)] } ?? []))
            .map { "+ " + $0 }.joined(separator: "\n")
    }

    /// Frage im Dialog: „A“, „A und B“, „A, B und C“.
    /// Neue Skills stehen mit Namen darin (sichtbar gemacht wie im Reiter „Änderungen“, je höchstens 64 Zeichen).
    public var question: String {
        var parts: [String] = []
        if !changes.isEmpty { parts.append(L("%@ lockert die Rückfragen", Self.list(changes))) }
        let added = addedSkills
        if !added.isEmpty {
            let names = added.map { L("„%@“", ChangeText.visible(String($0.prefix(SkillCatalog.maxNameLength)))) }
            parts.append(added.count == 1 ? L("Skill %@ zugeschaltet", Self.list(names)) : L("Skills %@ zugeschaltet", Self.list(names)))
        }
        let tools = enabledTools
        if !tools.isEmpty {
            let names = tools.map { L("„%@“", Self.shown($0)) }
            parts.append(tools.count == 1 ? L("Tool %@ eingeschaltet", Self.list(names)) : L("Tools %@ eingeschaltet", Self.list(names)))
        }
        if enablesShell { parts.append(L("Shell eingeschaltet")) }
        parts += voiceEndpoints.map(ApprovalTexts.voiceEndpointQuestion)
        if let m = cloudModel { parts.append(ApprovalTexts.cloudModelQuestion(m)) }
        if let f = noticeFeed { parts.append(ApprovalTexts.noticeFeedQuestion(f)) }
        if parts.count > 1 { parts = [L("%@, dazu %@", parts[0], Self.list(Array(parts.dropFirst())))] }
        return L("settings.json wurde von außen geändert: %@. Übernehmen?", parts.joined())
    }

    private static func list(_ items: [String]) -> String {
        items.count < 2 ? items.joined() : L("%@ und %@", items.dropLast().joined(separator: ", "), items[items.count - 1])
    }
}

/// Die eine wirksame Rückfrage-Einstellung (Modus, Prüfer-Modell) für die Regeln, dazu die wirksam eingeschalteten Skills für den
/// Systemprompt und die abgeschalteten eigenen Tools (Abschnitt 2: jede Lockerung von außen erst nach Bestätigung).
/// Lockern nur nach Bestätigung (Reiter oder Frage), verschärfen sofort: sonst könnte das Modell settings.json
/// (Editor, MCP-Dateiwerkzeug) umschreiben und sich selbst freischalten.
public final class ApprovalRules: Sendable {
    private struct State {
        var effective: Settings
        var pending: PendingRelaxation?
    }

    private let state: OSAllocatedUnfairLock<State>

    public init(_ settings: Settings = Settings()) { state = OSAllocatedUnfairLock(initialState: State(effective: settings)) }

    /// Nur Modus, Prüfer-Modell, Skills, abgeschaltete Tools, Shell, Spracherkennung/Vorlesen (`voice`), das Modell und der ntfy-Feed sind
    /// maßgeblich.
    public var effective: Settings { state.withLock { $0.effective } }
    /// Lockerung von außen, die auf Antwort wartet; höchstens eine.
    public var pending: PendingRelaxation? { state.withLock { $0.pending } }
    public var policy: ApprovalPolicy { ApprovalPolicy(approvals: effective.approvals) }
    public var level: ApprovalLevel { effective.approvals.level }

    /// Vom Nutzer bestätigt (Reiter, Start): gilt sofort. Eine offene Frage wird gegen den neuen Stand neu bewertet;
    /// bleibt nichts zu lockern, entfällt sie.
    public func apply(_ settings: Settings) {
        state.withLock { st in
            st.effective = settings
            guard let p = st.pending else { return }
            let candidate = p.relaxed(onto: settings)
            st.pending = candidate.needsConfirmation(from: settings)
                ? PendingRelaxation(strict: settings, requested: candidate, changes: candidate.approvalRelaxations(from: settings)) : nil
        }
    }

    /// Von außen geändert (nicht der eigene letzte Schreibvorgang), bewertet gegen den wirksamen Stand:
    /// Verschärfen gilt sofort und macht eine offene Frage hinfällig. Lockert es, gilt sofort das Strengste aus alt und neu,
    /// die Frage ersetzt eine offene, und der Aufrufer schreibt `strict` zurück und zeigt sie.
    public func applyExternal(_ new: Settings) -> PendingRelaxation? {
        state.withLock { st in
            guard new.needsConfirmation(from: st.effective) else {
                if !new.hasSameApprovals(as: st.effective) { st.pending = nil }
                st.effective = new
                return nil
            }
            let pending = PendingRelaxation(
                strict: new.strictestApprovals(with: st.effective), requested: new, changes: new.approvalRelaxations(from: st.effective))
            st.effective = pending.strict
            st.pending = pending
            return pending
        }
    }

    /// „Übernehmen“: nur für die gerade offene Frage. Liefert `base` mit der Lockerung auf dem wirksamen Stand
    /// (Verschärfungen seit der Frage bleiben), das jetzt gilt und gespeichert werden soll; nil, wenn die Frage inzwischen
    /// ersetzt oder erledigt ist.
    public func confirm(_ pending: PendingRelaxation, onto base: Settings) -> Settings? {
        state.withLock { st in
            guard st.pending == pending else { return nil }
            let relaxed = pending.relaxed(onto: st.effective)
            var s = base
            s.approvals = relaxed.approvals
            s.skills = relaxed.skills
            s.disabledTools = relaxed.disabledTools
            s.shell = relaxed.shell
            s.voice.stt = relaxed.voice.stt
            s.voice.tts = relaxed.voice.tts
            s.model = relaxed.model
            s.notices.ntfy = relaxed.notices.ntfy
            st.effective = s
            st.pending = nil
            return s
        }
    }

    /// „Ablehnen“ oder Fenster zu: das Strengste bleibt.
    public func reject() { state.withLock { $0.pending = nil } }

    /// Grundlage zum Speichern aus dem Reiter: der Stand auf der Platte mit dem Strengsten aus Platte und wirksamem Stand,
    /// damit eine noch nicht geladene Verschärfung von außen bleibt und eine Lockerung dort nicht mitgespeichert wird.
    public func mergedForSave(_ disk: Settings) -> Settings { disk.strictestApprovals(with: effective) }

    /// `settings` mit den wirksamen Rückfrage-Werten: der Reiter zeigt nie einen unbestätigten Stand.
    public func overlay(_ settings: Settings) -> Settings {
        let e = effective
        var s = settings
        s.approvals = e.approvals
        s.skills = e.skills
        s.disabledTools = e.disabledTools
        s.shell = e.shell
        s.voice = e.voice
        s.model = e.model
        s.notices.ntfy = e.notices.ntfy
        return s
    }
}
