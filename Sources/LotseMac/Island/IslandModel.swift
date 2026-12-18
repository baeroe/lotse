import Foundation
import LotseCore
import Observation

/// Hält den Insel-Zustand und plant den Ablauf der Lesezeit selbst.
@Observable
public final class IslandModel {
    public private(set) var state = IslandState()
    /// Für den Hinweis beim Bestätigen.
    public var pttKey = PushToTalkKey.rightOption
    /// Modus; in „Bypass“ zeigt der Ruhe-Punkt einen Hinweis.
    public var approvalLevel = ApprovalLevel.auto
    /// Anbieter des wirksamen Cloud-Modells (nil: lokal über Ollama); die Antwortkarte nennt ihn klein im Kopf.
    public var cloudProvider: String?
    /// Pegel des Mikrofons, je Puffer gesetzt; läuft nicht durch den Zustand, nur der Indikator liest ihn je Bild.
    @ObservationIgnored public let level = IslandLevel()

    /// Knopf „Stopp“ einer Wachen-Meldung gedrückt (Wache).
    @ObservationIgnored public var onWatchStop: ((String) -> Void)?
    /// Knopf „Öffnen“ einer Meldung mit Link gedrückt (Meldung).
    @ObservationIgnored public var onNoticeOpen: ((String) -> Void)?
    /// Rahmen des Knopfs („Stopp“, „Öffnen“) im Panel (SwiftUI-Koordinaten, oben links), solange er zu sehen ist; das Panel
    /// nimmt nur dort Klicks an.
    @ObservationIgnored public var actionButtonFrame: CGRect?
    /// Nach jedem Wechsel des Modus (Panel, App: Wachen warten während eines Nutzer-Zugs, Meldungen danach).
    @ObservationIgnored public var modeObservers: [(IslandMode) -> Void] = []

    /// Agenten-Sitzungen in Pill-Reihenfolge (`SessionBook.sessions`); gezeigt nur nach `showsPills`.
    public var sessions: [AgentSession] = [] { didSet { pillsChanged() } }
    /// Schalter „Pills über der Sprechtaste“ (`Settings.sessions.pills`).
    public var pillsEnabled = true { didSet { pillsChanged() } }
    /// Kurz angetippt (oder Vorführung): Pills stehen in Ruhe, bis die Zeit abläuft oder etwas anderes kommt.
    public private(set) var pillsTapped = false
    /// Hinweis unter den Pills (Vorführung nach dem Einrichten), nur solange sie angetippt stehen.
    public private(set) var pillHint: String?
    /// Pill angeklickt (Sprung zur Sitzung).
    @ObservationIgnored public var onPill: ((AgentSession) -> Void)?
    /// Rahmen der Pills im Panel (SwiftUI-Koordinaten, oben links), solange sie zu sehen sind; das Panel nimmt nur dort Klicks an.
    @ObservationIgnored public var pillFrames: [String: CGRect] = [:]
    /// Pills ein- oder ausgeblendet (Panel: Klicks annehmen, Bildschirm wählen).
    @ObservationIgnored public var pillObservers: [(Bool) -> Void] = []
    @ObservationIgnored private var pillsWereShown = false
    @ObservationIgnored private var tapTimeout: Task<Void, Never>?
    /// Anzeigedauer nach dem Antippen (Tests kürzen sie).
    @ObservationIgnored var tapSeconds = SessionPills.tapSeconds

    /// Pills sind gerade zu sehen (`SessionPills.shown`).
    public var showsPills: Bool {
        SessionPills.shown(mode: state.mode, confirming: state.pendingConfirm != nil, tapped: pillsTapped, enabled: pillsEnabled,
                           count: sessions.count)
    }

    /// Sprechtaste kurz angetippt, ohne zu sprechen: in Ruhe stehen die Pills `seconds` lang (mit `hint` als Vorführung).
    /// Nur, wenn die Insel ruht; sonst nichts.
    public func tapPills(hint: String? = nil, seconds: Double? = nil) {
        guard case .idle = state.mode else { return }
        pillsTapped = true
        pillHint = hint
        tapTimeout?.cancel()
        let wait = seconds ?? tapSeconds
        tapTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.endTap()
        }
        pillsChanged()
    }

    /// Pills nach dem Antippen wieder weg (Zeit um, Klick auf eine Pill, etwas anderes kommt).
    public func endTap() {
        tapTimeout?.cancel()
        tapTimeout = nil
        guard pillsTapped else { return }
        pillsTapped = false
        pillHint = nil
        pillsChanged()
    }

    private func pillsChanged() {
        let shown = showsPills || pillHint != nil
        guard shown != pillsWereShown else { return }
        pillsWereShown = shown
        if !shown { pillFrames = [:] }
        for observer in pillObservers { observer(shown) }
    }

    @ObservationIgnored private var timeout: Task<Void, Never>?
    /// Anzeigedauer der Vorschau eines Screenshots (Tests kürzen sie).
    @ObservationIgnored var previewSeconds = IslandState.previewSeconds
    @ObservationIgnored private var previewTimeout: Task<Void, Never>?

    public init() {}

    public func send(_ event: IslandEvent) {
        let before = state.mode, shown = state.preview
        state.reduce(event)
        if state.preview != shown { schedulePreviewEnd() }
        guard state.mode != before else { return }
        let mode = state.mode
        if mode != .idle, pillsTapped { endTap() }  // etwas anderes kommt: das Antippen ist vorbei (beim Zuhören zeigt sie der Modus)
        defer {
            pillsChanged()
            for observer in modeObservers { observer(mode) }  // erst nach dem Zeitplan, ein Beobachter darf neu senden
        }
        timeout?.cancel()
        timeout = nil
        let seconds: Double
        switch state.mode {
        case .answer(_, let text, let notice): seconds = IslandState.readingTime(for: [text, notice ?? ""].joined(separator: "\n"))
        case .error(let message): seconds = IslandState.readingTime(for: message)
        case .watch(_, let title, let text): seconds = IslandState.readingTime(for: title + "\n" + text)
        // Mit Knopf etwas länger: man muss erst hinkommen.
        case .notice(_, let title, let text, let link, _): seconds = IslandState.readingTime(for: title + "\n" + text) + (link ? 3 : 0)
        default: return
        }
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.send(.timeout)
        }
    }

    /// Neue Vorschau: läuft nach `previewSeconds` ab; ist sie schon weg, nichts mehr.
    private func schedulePreviewEnd() {
        previewTimeout?.cancel()
        previewTimeout = nil
        guard state.preview != nil else { return }
        let seconds = previewSeconds
        previewTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.send(.previewEnded)
        }
    }
}
