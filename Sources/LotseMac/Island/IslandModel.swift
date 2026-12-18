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

    /// „Das musst du tun“ (`Leitstelle.book.attention`); gezeigt nur nach `showsList`.
    public var attention: [AttentionItem] = [] { didSet { listChanged() } }
    /// Schalter „Liste beim Halten der Sprechtaste“ (`Settings.sessions.list`).
    public var listEnabled = true { didSet { listChanged() } }
    /// Kurz angetippt (oder Vorführung): die Liste steht in Ruhe, bis die Zeit abläuft oder etwas anderes kommt.
    public private(set) var listTapped = false
    /// Hinweis unter der Liste (Vorführung nach dem Einrichten), nur solange sie angetippt steht.
    public private(set) var listHint: String?
    /// Eintrag angeklickt (Sprung zur Sitzung).
    @ObservationIgnored public var onAttention: ((AttentionItem) -> Void)?
    /// Rahmen der Einträge im Panel (SwiftUI-Koordinaten, oben links), solange sie zu sehen sind; das Panel nimmt nur dort Klicks an.
    @ObservationIgnored public var listFrames: [String: CGRect] = [:]
    /// Liste ein- oder ausgeblendet (Panel: Klicks annehmen, Bildschirm wählen).
    @ObservationIgnored public var listObservers: [(Bool) -> Void] = []
    @ObservationIgnored private var listWasShown = false
    @ObservationIgnored private var tapTimeout: Task<Void, Never>?
    /// Anzeigedauer nach dem Antippen (Tests kürzen sie).
    @ObservationIgnored var tapSeconds = AttentionList.tapSeconds

    /// Die Liste ist gerade zu sehen (`AttentionList.shown`).
    public var showsList: Bool {
        AttentionList.shown(mode: state.mode, confirming: state.pendingConfirm != nil, tapped: listTapped, enabled: listEnabled,
                            count: attention.count)
    }

    /// Sprechtaste kurz angetippt, ohne zu sprechen: in Ruhe steht die Liste `seconds` lang (mit `hint` als Vorführung).
    /// Nur, wenn die Insel ruht; sonst nichts.
    public func tapList(hint: String? = nil, seconds: Double? = nil) {
        guard case .idle = state.mode else { return }
        listTapped = true
        listHint = hint
        tapTimeout?.cancel()
        let wait = seconds ?? tapSeconds
        tapTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.endTap()
        }
        listChanged()
    }

    /// Liste nach dem Antippen wieder weg (Zeit um, Klick auf einen Eintrag, etwas anderes kommt).
    public func endTap() {
        tapTimeout?.cancel()
        tapTimeout = nil
        guard listTapped else { return }
        listTapped = false
        listHint = nil
        listChanged()
    }

    private func listChanged() {
        let shown = showsList || listHint != nil
        guard shown != listWasShown else { return }
        listWasShown = shown
        if !shown { listFrames = [:] }
        for observer in listObservers { observer(shown) }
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
        if mode != .idle, listTapped { endTap() }  // etwas anderes kommt: das Antippen ist vorbei (beim Zuhören zeigt sie der Modus)
        defer {
            listChanged()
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
