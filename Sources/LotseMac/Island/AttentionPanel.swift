import AppKit
import LotseCore
import Observation
import SwiftUI

/// Zustand des Panels „Das musst du tun“ (Kürzel `sessions.listKey`): Einträge, Auswahl, letzte Rückmeldung.
@Observable
public final class AttentionPanelModel {
    public var items: [AttentionItem] = [] { didSet { keepSelection(oldValue) } }
    public private(set) var selected = 0
    /// Rückmeldung nach einer Antwort, die nicht ankam.
    public var message: String?

    /// Sprung, direkte Antwort (liefert die Rückmeldung bei einem Problem), Abhaken, Schließen.
    @ObservationIgnored public var onJump: ((AttentionItem) -> Void)?
    @ObservationIgnored public var onAnswer: ((AttentionItem, AttentionItem.Answer) -> String?)?
    @ObservationIgnored public var onDismiss: ((AttentionItem) -> Void)?
    @ObservationIgnored public var onClose: (() -> Void)?

    public init() {}

    public var current: AttentionItem? { items.indices.contains(selected) ? items[selected] : nil }

    public func select(_ index: Int) {
        guard !items.isEmpty else { selected = 0; return }
        selected = min(max(0, index), items.count - 1)
        message = nil
    }

    /// Nach einem Wechsel der Liste bleibt derselbe Eintrag gewählt, sonst die Stelle.
    private func keepSelection(_ old: [AttentionItem]) {
        if old.indices.contains(selected), let i = items.firstIndex(where: { $0.id == old[selected].id }) {
            selected = i
        } else {
            selected = min(selected, max(0, items.count - 1))
        }
    }

    /// Eine Taste im Panel; `true`, wenn sie etwas bedeutet.
    @discardableResult public func handle(_ key: AttentionList.Key) -> Bool {
        switch key {
        case .up: select(selected - 1)
        case .down: select(selected + 1)
        case .close: onClose?()
        case .jump:
            guard let item = current else { return true }
            onJump?(item)
        case .dismiss:
            guard let item = current else { return true }
            onDismiss?(item)
        case .allow, .deny, .option:
            guard let item = current else { return true }
            guard let answer = AttentionList.answer(key, for: item) else {
                message = item.canAnswer ? AttentionList.problemText(.wrongAnswer) : AttentionList.problemText(.notAnswerable)
                return true
            }
            answerCurrent(item, answer)
        }
        return true
    }

    public func answerCurrent(_ item: AttentionItem, _ answer: AttentionItem.Answer) {
        message = onAnswer?(item, answer)
    }
}

/// Inhalt des Panels.
public struct AttentionPanelView: View {
    let model: AttentionPanelModel
    @Environment(\.colorScheme) private var scheme

    public init(model: AttentionPanelModel) { self.model = model }

    public static let width = 540.0

    public var body: some View {
        let p = IslandPalette.forScheme(scheme)
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Das musst du tun"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(p.fg)
                .padding(.horizontal, 10)
            if model.items.isEmpty {
                Text(L("Gerade wartet nichts auf dich."))
                    .font(.system(size: 12.5))
                    .foregroundStyle(p.muted)
                    .padding(.horizontal, 10)
                    .frame(height: AttentionListView.rowHeight)
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                    let isSelected = index == model.selected
                    Button { model.select(index); model.handle(.jump) } label: {
                        AttentionRow(item: item, palette: p, selected: isSelected, showsSummary: true)
                    }
                    .buttonStyle(.plain)
                    .help(item.title)
                    if isSelected {
                        AnswerButtons(item: item, palette: p) { model.answerCurrent(item, $0) }
                    }
                }
            }
            if let message = model.message {
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(p.amber)
                    .padding(.horizontal, 10)
            }
            Text(AttentionList.keyHints(for: model.current))
                .font(.system(size: 11))
                .foregroundStyle(p.muted)
                .padding(.horizontal, 10)
        }
        .padding(10)
        .frame(width: Self.width, alignment: .leading)
        .background(ListBackground(palette: p, radius: 16))
        .padding(16)  // Platz für den Schatten
    }
}

/// Knöpfe unter dem gewählten Eintrag: Erlauben/Ablehnen bzw. die Optionen einer Frage; ohne direkte Antwort ein Hinweis.
private struct AnswerButtons: View {
    let item: AttentionItem
    let palette: IslandPalette
    let onAnswer: (AttentionItem.Answer) -> Void

    var body: some View {
        Group {
            if item.canAnswer {
                HStack(spacing: 6) {
                    ForEach(Array(item.answers.enumerated()), id: \.offset) { _, answer in
                        Button(AttentionList.label(answer)) { onAnswer(answer) }
                            .controlSize(.small)
                    }
                }
            } else if item.kind.waitsForUser {
                Text(L("Antworten geht nur im Terminal."))
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.muted)
            }
        }
        .padding(.leading, 37)
        .padding(.bottom, 4)
    }
}

/// Schwebendes Panel mit Fokus: nimmt Tasten an, ohne Lotse nach vorn zu holen; schließt, sobald es den Fokus verliert.
public final class AttentionPanel: NSPanel, NSWindowDelegate {
    public let model: AttentionPanelModel

    public init(model: AttentionPanelModel) {
        self.model = model
        super.init(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        delegate = self
        contentView = NSHostingView(rootView: AttentionPanelView(model: model))
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }

    /// Oben in der Mitte des Bildschirms, an dem gearbeitet wird.
    public func present(on screen: NSScreen?) {
        guard let screen = screen ?? NSScreen.main, let view = contentView else { return }
        let size = view.fittingSize
        let frame = screen.visibleFrame
        setFrame(CGRect(x: frame.midX - size.width / 2, y: frame.maxY - size.height - 90, width: size.width, height: size.height), display: true)
        makeKeyAndOrderFront(nil)
    }

    /// Höhe folgt der Liste; Oberkante bleibt stehen.
    public func fitHeight() {
        guard isVisible, let view = contentView else { return }
        let size = view.fittingSize
        let top = frame.maxY
        setFrame(CGRect(x: frame.midX - size.width / 2, y: top - size.height, width: size.width, height: size.height), display: true)
    }

    public override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown,
           let key = AttentionList.key(keyCode: Int(event.keyCode), characters: event.charactersIgnoringModifiers ?? "",
                                       modifiers: UInt64(event.modifierFlags.rawValue) & PushToTalkKey.modifierMask) {
            model.handle(key)
            return
        }
        super.sendEvent(event)
    }

    public override func cancelOperation(_ sender: Any?) { model.handle(.close) }

    public func windowDidResignKey(_ notification: Notification) { model.onClose?() }
}
