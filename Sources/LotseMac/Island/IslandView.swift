import AppKit
import LotseCore
import SwiftUI

/// Die Insel (Insel-Entwurf `docs/design/island/`): oben mittig ein frei schwebender Indikator, darunter eine Textblase aus
/// Glas, die es nur gibt, solange Text da ist. In Ruhe ein Glaspunkt von 8 pt direkt unter der Leiste. Die Blase ist so breit
/// wie ihr Inhalt (höchstens 420 pt) und höchstens 280 pt hoch; sie federt zwischen den Zuständen, ihr Inhalt blendet nur über.
public struct IslandView: View {
    let mode: IslandMode
    /// Offene Rückfrage (auch während per Sprache geantwortet wird; `IslandState.pendingConfirm`).
    let pending: (user: String, card: ConfirmCard)?
    /// Höhe der Notch bzw. der Menüleiste: darunter beginnt die Insel.
    let bar: Double
    let pttKey: PushToTalkKey
    let level: ApprovalLevel
    /// Anbieter des Cloud-Modells, nil bei Ollama.
    let cloud: String?
    /// Vorschau des letzten Screenshots (kleines JPEG, `IslandState.preview`), nur beim Arbeiten.
    let preview: Data?
    /// Pegel des Mikrofons (nur der Indikator liest ihn).
    let micLevel: IslandLevel?
    /// Fester Stand des Indikators (Bilder); nil: er bewegt sich.
    let snapshot: IndicatorSnapshot?
    /// Knopf einer Meldung („Stopp" der Wache, „Öffnen" einer Meldung mit Link) mit ihrer Kennung; nil in Bildern.
    let onAction: ((String) -> Void)?
    /// Rahmen des Knopfs im Fenster (oben links), nil, sobald er weg ist; das Panel nimmt nur dort Klicks an.
    let onActionFrame: ((CGRect?) -> Void)?
    /// „Das musst du tun“ unter dem Gesicht (beim Zuhören) bzw. unter dem Punkt (angetippt); leer = keine.
    let attention: [AttentionItem]
    /// Hinweis unter der Liste (Vorführung nach dem Einrichten).
    let listHint: String?
    let onAttention: ((AttentionItem) -> Void)?
    /// Rahmen je Eintrag (Kennung), nil, sobald er weg ist; das Panel nimmt dort Klicks an.
    let onListFrame: ((String, CGRect?) -> Void)?

    @State private var listHeight = 0.0

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(mode: IslandMode, pending: (user: String, card: ConfirmCard)? = nil, bar: Double, pttKey: PushToTalkKey = .rightOption,
         level: ApprovalLevel = .auto, cloud: String? = nil, preview: Data? = nil,
         micLevel: IslandLevel? = nil, snapshot: IndicatorSnapshot? = nil, onAction: ((String) -> Void)? = nil,
         onActionFrame: ((CGRect?) -> Void)? = nil, attention: [AttentionItem] = [], listHint: String? = nil,
         onAttention: ((AttentionItem) -> Void)? = nil, onListFrame: ((String, CGRect?) -> Void)? = nil) {
        self.mode = mode
        self.pending = pending
        self.bar = bar
        self.pttKey = pttKey
        self.level = level
        self.cloud = cloud
        self.preview = preview
        self.micLevel = micLevel
        self.snapshot = snapshot
        self.onAction = onAction
        self.onActionFrame = onActionFrame
        self.attention = attention
        self.listHint = listHint
        self.onAttention = onAttention
        self.onListFrame = onListFrame
    }

    /// Feder für Indikator und Blase (wie im Entwurf).
    static let spring = Animation.spring(response: 0.38, dampingFraction: 0.86)
    /// Radius des Indikators: 68 pt beim Zuhören und Erkennen, sonst 48 pt; in Ruhe 8 pt (unsichtbar, der Punkt steht da).
    static let radiusListening = 34.0, radiusActive = 24.0, radiusIdle = 4.0
    /// Abstand des Indikators zur Leiste, der Blase zum Indikator.
    static let indicatorGap = 6.0, bubbleGap = 12.0

    private var isIdle: Bool { if case .idle = mode { true } else { false } }
    private var hearing: Bool {
        switch mode {
        case .listening, .recognizing: true
        default: false
        }
    }

    /// Erkennen dauert oft nur 40 ms: der Indikator bleibt so groß wie beim Zuhören und wird erst beim Arbeiten kleiner.
    static func radius(for mode: IslandMode, pending: Bool) -> Double {
        switch mode {
        case .idle: radiusIdle
        case .listening, .recognizing: pending ? radiusActive : radiusListening
        default: radiusActive
        }
    }

    /// Oberkante der Blase: 12 pt unter dem Indikator.
    static func bubbleTop(bar: Double, radius: Double) -> Double { bar + indicatorGap + 2 * max(radiusIdle, radius) + bubbleGap }

    /// Oberkante der Liste: 10 pt unter dem Indikator, in Ruhe (angetippt) knapp unter dem Punkt.
    static func listTop(bar: Double, radius: Double, idle: Bool) -> Double {
        idle ? bar + 14 : bar + indicatorGap + 2 * max(radiusIdle, radius) + 10
    }

    /// Modus, den der Ruhe-Punkt anzeigt: nur in Ruhe und nur in „Bypass“.
    static func idleHint(mode: IslandMode, level: ApprovalLevel) -> ApprovalLevel? {
        guard case .idle = mode, level == .bypass else { return nil }
        return level
    }

    /// Ein Element je Zustand für VoiceOver, gelesen wird, was zu sehen ist; Indikator und Punkt sind Schmuck.
    static func voiceOverLabel(for mode: IslandMode, pending: ConfirmCard? = nil, key: String, level: ApprovalLevel = .auto,
                               cloud: String? = nil) -> String? {
        switch mode {
        case .idle:
            return level == .bypass ? L("Lotse: Bypass, ohne Rückfragen") : nil
        case .listening(let t), .recognizing(let t):
            if let pending { return pending.plain + (t.isEmpty ? "" : "\n" + t.text) }
            return t.isEmpty ? L("Lotse hört zu") : L("Lotse hört zu: %@", t.text)
        case .working(let user, _, _): return [user, mode.workingLine ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
        case .confirm(_, let card): return "\(card.plain)\n" + L("%@ halten und ja sagen, oder Escape zum Abbrechen", key)
        case .answer(let user, let text, let notice):
            return [user, cloud.map { L("Cloud · %@", $0) } ?? "", text, notice ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
        case .error(let message): return message
        case .watch(_, let title, let text): return L("Wache „%@“", title) + "\n" + text  // Stoppen per Menüleiste
        case .notice(_, let title, let text, _, _): return title + "\n" + text  // Öffnen und Abhaken per Menüleiste
        }
    }

    public var body: some View {
        let p = IslandPalette.forScheme(scheme)
        let radius = Self.radius(for: mode, pending: pending != nil)
        let bubble = BubbleModel.make(mode: mode, pending: pending, cloud: cloud, preview: preview)
        let spokenList = AttentionListView.spoken(attention) + [listHint].compactMap { $0 }
        let label = [Self.voiceOverLabel(for: mode, pending: pending?.card, key: pttKey.displayName, level: level, cloud: cloud)]
            .compactMap { $0 }.filter { !$0.isEmpty } + spokenList
        let listShown = !attention.isEmpty || listHint != nil
        let listSpace = listShown && !isIdle ? listHeight + 10 : 0
        ZStack(alignment: .top) {
            dot(p)
                .padding(.top, bar + 2)
                .opacity(isIdle ? 1 : 0)
            IndicatorView(radius: radius, pose: IndicatorPose.of(mode), tone: pending != nil && hearing ? .amber : nil,
                          level: micLevel, snapshot: snapshot)
                .padding(.top, bar + Self.indicatorGap - IndicatorDrawing.top)
                .opacity(isIdle ? 0 : 1)
            BubbleView(model: bubble, palette: p, pttKey: pttKey, recognizing: { if case .recognizing = mode { true } else { false } }(),
                       reduceMotion: reduceMotion, onAction: onAction, onActionFrame: onActionFrame)
                .padding(.top, Self.bubbleTop(bar: bar, radius: radius) + listSpace)
            if listShown {
                AttentionListView(items: attention, hint: listHint, palette: p, onItem: onAttention, onItemFrame: onListFrame)
                    .onGeometryChange(for: Double.self) { $0.size.height } action: { listHeight = $0 }
                    .padding(.top, Self.listTop(bar: bar, radius: radius, idle: isIdle))
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.92, anchor: .top)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .animation(reduceMotion ? nil : Self.spring, value: radius)
        .animation(.easeOut(duration: 0.2), value: isIdle)
        .animation(reduceMotion ? nil : Self.spring, value: listSpace)
        .animation(.easeOut(duration: 0.18), value: listShown)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label.joined(separator: "\n"))
        .accessibilityHidden(label.isEmpty)
    }

    /// Ruhe-Punkt: Glas, 8 pt; „Bypass" mit Bernstein-Rand wie die Rückfrage.
    private func dot(_ p: IslandPalette) -> some View {
        let amber = Self.idleHint(mode: mode, level: level) == .bypass
        return Circle()
            .fill(.ultraThinMaterial)
            .overlay { Circle().fill(amber ? p.amber.opacity(0.35) : p.glass) }
            .overlay { Circle().strokeBorder(amber ? p.amber : p.line, lineWidth: amber ? 1.5 : 1) }
            .frame(width: 8, height: 8)
    }
}

/// Knopf in der ersten Zeile einer Meldung.
struct BubbleAction: Equatable {
    var id: String
    var title: String
}

/// Inhalt der Textblase je Zustand (Insel-Entwurf `island.js`, `render`). nil: keine Blase (Ruhe, Zuhören ohne Worte).
struct BubbleModel: Equatable {
    /// Erste Zeile, worauf sich alles bezieht: die Nachricht des Nutzers, der Name der Wache.
    var meta = ""
    var esc = false
    var cloud: String?
    /// Knopf rechts oben: Kennung (Wache bzw. Meldung) und Beschriftung („Stopp", „Öffnen").
    var action: BubbleAction?
    /// Mitgeschriebenes beim Zuhören (ohne offene Rückfrage).
    var transcript: LiveTranscript?
    var card: ConfirmCard?
    /// Tastenzeile der Rückfrage.
    var hints = false
    /// Gesprochene Antwort auf die Rückfrage.
    var reply: LiveTranscript?
    /// Was Lotse gerade tut, solange kein Text des Modells läuft.
    var status: String?
    /// Vorschau des Screenshots unter der Statuszeile (JPEG).
    var preview: Data?
    /// Antwort, laufender Text eines Schritts oder Meldung einer Wache.
    var answer: String?
    var alert: String?
    var notice: String?

    static func make(mode: IslandMode, pending: (user: String, card: ConfirmCard)?, cloud: String?, preview: Data? = nil) -> BubbleModel? {
        var b = BubbleModel()
        switch mode {
        case .idle:
            return nil
        case .listening(let t), .recognizing(let t):
            if let pending {
                b.meta = pending.user
                b.card = pending.card
                b.reply = t
            } else {
                guard !t.isEmpty else { return nil }
                b.transcript = t
            }
        case .working(let user, let status, let text):
            b.meta = user
            b.esc = true
            if text.allSatisfy(\.isWhitespace) {
                b.status = status
                b.preview = preview
            } else {
                b.answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        case .confirm(let user, let card):
            b.meta = user
            b.card = card
            b.hints = true
        case .answer(let user, let text, let notice):
            b.meta = user
            b.cloud = cloud
            b.answer = text
            b.notice = notice
        case .error(let message):
            b.alert = message
        case .watch(let id, let title, let text):
            b.meta = L("Wache „%@“", title)
            b.action = id.flatMap { $0.isEmpty ? nil : BubbleAction(id: $0, title: L("Stopp")) }
            b.answer = text
        case .notice(let id, let title, let text, let link, _):
            b.meta = title
            b.action = link ? BubbleAction(id: id, title: L("Öffnen")) : nil
            b.answer = text
        }
        return b
    }
}

/// Maße der Blase (Insel-Entwurf): Innenabstand, Abstände, Schriften. Die Antwort passt `AnswerFit` ein.
enum BubbleMetrics {
    static let maxWidth = AnswerFit.maxWidth, maxHeight = AnswerFit.maxHeight
    static let padTop = 12.0, padBottom = 14.0, padX = AnswerFit.paddingX, gap = 6.0
    static var textWidth: Double { AnswerFit.textWidth }
    /// Mitgeschriebenes: 17/23, höchstens drei Zeilen.
    static let transcriptSize = 17.0, transcriptLine = 23.0, transcriptMax = 69.0
    /// Höchstens so viele Argumente in der Rückfrage; darüber eine Zeile „+ N weitere".
    static let maxFields = 6
    /// Breite rechts in der ersten Zeile (esc, Cloud, Stopp) samt Abstand.
    static func trailing(_ b: BubbleModel) -> Double {
        var w = 0.0
        let small = NSFont.systemFont(ofSize: 12)
        if b.esc { w += 12 + ("esc" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium)]).width + 12 }
        if let cloud = b.cloud { w += 12 + (L("Cloud · %@", cloud) as NSString).size(withAttributes: [.font: small]).width }
        if let a = b.action { w += 12 + (a.title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]).width + 26 }
        return w.rounded(.up)
    }

    /// Schrift der Antwort: größte Stufe, mit der die ganze Blase in 280 pt passt, sonst gekürzt.
    static func fit(_ b: BubbleModel) -> AnswerFit.Result? {
        guard let answer = b.answer else { return nil }
        var rest = padTop + padBottom
        if !b.meta.isEmpty {
            rest += Double(min(2, IslandText.lines(b.meta, size: 12, width: textWidth - trailing(b)))) * 16 + gap
        }
        if let notice = b.notice { rest += IslandText.height(notice, size: 12, lineHeight: 16, width: textWidth - 20) + 2 + gap }
        return AnswerFit.fit(rest: rest, cutNote: 16 + gap) { step in
            IslandText.height(answer, size: AnswerFit.steps[step].font, lineHeight: AnswerFit.steps[step].line, width: textWidth)
        }
    }

    /// Höhe des ganzen Mitgeschriebenen (über drei Zeilen blendet es oben aus).
    static func transcriptHeight(_ t: LiveTranscript) -> Double {
        IslandText.height(t.text, size: transcriptSize, lineHeight: transcriptLine, width: textWidth)
    }
}

/// Die Glasblase: misst ihren Inhalt in seiner Zielgröße und federt auf diese Größe; der Inhalt bricht dabei nicht neu um,
/// die Blase schneidet ihn zu. Ohne Text zieht sie sich auf 40 × 14 pt unter den Indikator zurück und blendet aus, ihr
/// letzter Inhalt blendet mit aus.
private struct BubbleView: View {
    let model: BubbleModel?
    let palette: IslandPalette
    let pttKey: PushToTalkKey
    let recognizing: Bool
    let reduceMotion: Bool
    let onAction: ((String) -> Void)?
    let onActionFrame: ((CGRect?) -> Void)?

    @State private var measured: CGSize?
    @State private var last: BubbleModel?

    var body: some View {
        let shown = model ?? last
        let size = model == nil || measured == nil
            ? CGSize(width: 40, height: 14)
            : CGSize(width: min(measured!.width, BubbleMetrics.maxWidth), height: min(measured!.height, BubbleMetrics.maxHeight + 60))
        let shape = RoundedRectangle(cornerRadius: min(20, size.height / 2), style: .continuous)
        ZStack(alignment: .topLeading) {
            shape.fill(palette.glass)
                .shadow(color: palette.shadow, radius: 25, y: 18)
                .shadow(color: .black.opacity(0.10), radius: 3, y: 2)
            shape.fill(.ultraThinMaterial)
            shape.fill(palette.glass)
            if let shown {
                BubbleContent(model: shown, palette: palette, pttKey: pttKey, recognizing: recognizing, reduceMotion: reduceMotion,
                              onAction: onAction, onActionFrame: onActionFrame)
                    .fixedSize()
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { if model != nil { measured = $0 } }
                    .frame(width: size.width, height: size.height, alignment: .topLeading)
                    .clipShape(shape)
            }
            shape.strokeBorder(palette.line, lineWidth: 1)
        }
        .frame(width: size.width, height: size.height)
        .opacity(model == nil || measured == nil ? 0 : 1)
        .animation(reduceMotion ? nil : IslandView.spring, value: size)
        .animation(.easeOut(duration: model == nil ? 0.14 : 0.18), value: model == nil)
        .onChange(of: model, initial: true) { _, new in if let new { last = new } }
    }
}

/// Inhalt der Blase in seiner natürlichen Größe (höchstens 420 pt breit).
private struct BubbleContent: View {
    let model: BubbleModel
    let palette: IslandPalette
    let pttKey: PushToTalkKey
    let recognizing: Bool
    let reduceMotion: Bool
    let onAction: ((String) -> Void)?
    let onActionFrame: ((CGRect?) -> Void)?

    private var fade: Animation? { .easeOut(duration: reduceMotion ? 0.12 : 0.22) }

    var body: some View {
        let p = palette, b = model
        CappedWidth(max: BubbleMetrics.textWidth) {
            VStack(alignment: .leading, spacing: BubbleMetrics.gap) {
                if !b.meta.isEmpty || b.esc || b.cloud != nil || b.action != nil { meta(b, p) }
                if let t = b.transcript { transcript(t, p) }
                if let card = b.card { ConfirmCardView(card: card, palette: p) }
                if let status = b.status {
                    Text(status)
                        .font(.system(size: 15))
                        .foregroundStyle(p.muted)
                        .lineLimit(1)
                        .id(status)
                        .transition(.opacity.animation(.easeOut(duration: 0.15)))
                }
                if let preview = b.preview, let image = NSImage(data: preview) {
                    ShotPreview(image: image, palette: p)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94, anchor: .top)))
                }
                if let answer = b.answer, let fit = BubbleMetrics.fit(b) { self.answer(answer, fit, p) }
                if let alert = b.alert {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        warning(p, size: 13)
                        lines(alert, size: 15, line: 21)
                    }
                }
                if let notice = b.notice {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        warning(p, size: 11)
                        lines(notice, size: 12, line: 16).foregroundStyle(p.muted)
                    }
                    .padding(.top, 2)
                }
                if b.hints { hints(p) }
                if let reply = b.reply { replyRow(reply, p) }
            }
            .animation(fade, value: b)
        }
        .padding(.top, BubbleMetrics.padTop)
        .padding(.bottom, BubbleMetrics.padBottom)
        .padding(.horizontal, BubbleMetrics.padX)
        .foregroundStyle(p.fg)
    }

    private func lines(_ text: String, size: Double, line: Double, weight: Font.Weight = .regular) -> some View {
        Text(text)
            .font(.system(size: size, weight: weight))
            .lineSpacing(IslandText.spacing(size: size, lineHeight: line))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func warning(_ p: IslandPalette, size: Double) -> some View {
        Image(systemName: "exclamationmark.triangle").font(.system(size: size)).foregroundStyle(p.red).accessibilityHidden(true)
    }

    /// Erste Zeile: Frage/Wache/Meldung gedämpft (höchstens zwei Zeilen), rechts esc, Cloud-Anbieter oder der Knopf.
    private func meta(_ b: BubbleModel, _ p: IslandPalette) -> some View {
        HStack(alignment: b.action != nil ? .center : .top, spacing: 12) {
            Text(b.meta)
                .font(.system(size: 12))
                .lineSpacing(IslandText.spacing(size: 12, lineHeight: 16))
                .foregroundStyle(p.muted)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if b.esc { KeyCap(label: "esc", palette: p, color: p.muted) }
            if let cloud = b.cloud {
                Text(L("Cloud · %@", cloud)).font(.system(size: 12)).foregroundStyle(p.muted).lineLimit(1).fixedSize()
            }
            if let a = b.action {
                Button { onAction?(a.id) } label: {
                    Text(a.title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(p.fg)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 6).fill(p.key))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(p.line, lineWidth: 1))
                        .fixedSize()
                }
                .buttonStyle(.plain)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onActionFrame?($0) }
                .onDisappear { onActionFrame?(nil) }
            }
        }
    }

    /// Mitgeschriebenes: 17/23, die neuesten Worte bleiben unten, über drei Zeilen blendet der Anfang oben aus. Beim Erkennen
    /// ganz gedämpft.
    private func transcript(_ t: LiveTranscript, _ p: IslandPalette) -> some View {
        let height = BubbleMetrics.transcriptHeight(t)
        let over = height > BubbleMetrics.transcriptMax + 1
        return (Text(t.stable).foregroundStyle(recognizing ? p.muted : p.fg) + Text(t.volatile).foregroundStyle(p.muted))
            .font(.system(size: BubbleMetrics.transcriptSize))
            .lineSpacing(IslandText.spacing(size: BubbleMetrics.transcriptSize, lineHeight: BubbleMetrics.transcriptLine))
            .fixedSize(horizontal: false, vertical: true)
            .frame(height: min(height, BubbleMetrics.transcriptMax), alignment: .bottom)
            .clipped()
            .mask {
                if over {
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.46)], startPoint: .top, endPoint: .bottom)
                } else {
                    Rectangle()
                }
            }
    }

    /// Antwort in der Stufe von `AnswerFit`; gekürzt: ganze Zeilen, das Ende blendet aus, darunter „Antwort gekürzt".
    @ViewBuilder private func answer(_ text: String, _ fit: AnswerFit.Result, _ p: IslandPalette) -> some View {
        let body = Text(text)
            .font(.system(size: fit.font))
            .lineSpacing(IslandText.spacing(size: fit.font, lineHeight: fit.lineHeight))
            .fixedSize(horizontal: false, vertical: true)
        if let shown = fit.lines {
            body
                .frame(height: Double(shown) * fit.lineHeight, alignment: .top)
                .clipped()
                .mask {
                    LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 1 - 26 / (Double(shown) * fit.lineHeight)),
                                           .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
                }
                .id(fit.step * 1000 + shown)
            Text(L("Antwort gekürzt")).font(.system(size: 12)).foregroundStyle(p.muted)
        } else {
            body.id(fit.step) // Schriftwechsel bricht neu um: kurz überblenden statt springen
                .transition(.opacity.animation(.easeOut(duration: 0.15)))
        }
    }

    /// Tastenzeile der Rückfrage, durch eine Linie abgesetzt.
    private func hints(_ p: IslandPalette) -> some View {
        HStack(spacing: 6) {
            KeyCap(label: pttKey.displayName, palette: p)
            Text(L("halten und „ja“ sagen"))
            Text(verbatim: "·")
            KeyCap(label: "esc", palette: p)
            Text(L("abbrechen"))
        }
        .font(.system(size: 12))
        .foregroundStyle(p.muted)
        .lineLimit(1)
        .fixedSize()
        .frame(height: 21, alignment: .bottom)
        .frame(maxWidth: .infinity, alignment: .leading) // Linie darüber über die ganze Blase
        .padding(.top, 10 + 6)
        .overlay(alignment: .top) { Rectangle().fill(p.line).frame(height: 1).padding(.top, 6) }
    }

    /// Gesprochene Antwort auf die Rückfrage an Stelle der Tastenzeile.
    private func replyRow(_ t: LiveTranscript, _ p: IslandPalette) -> some View {
        (Text(t.stable) + Text(t.volatile).foregroundStyle(p.muted))
            .font(.system(size: 15))
            .lineLimit(1)
            .truncationMode(.head)
            .frame(height: 21, alignment: .bottom)
            .padding(.top, 10 + 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(p.line).frame(height: 1).padding(.top, 6) }
    }
}

/// Rückfrage: menschliche Zeile, darunter gedämpft Werkzeug und Grund, dann die Argumente als Liste (immer sichtbar, Werte in
/// der Mitte gekürzt, damit Anfang und Ende stehen bleiben).
private struct ConfirmCardView: View {
    let card: ConfirmCard
    let palette: IslandPalette

    var body: some View {
        let p = palette
        VStack(alignment: .leading, spacing: 3) {
            Text(card.title)
                .font(.system(size: 15, weight: .semibold))
                .lineSpacing(IslandText.spacing(size: 15, lineHeight: 20, weight: .semibold))
                .lineLimit(3)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
            if !card.detail.isEmpty {
                Text(card.detail).font(.system(size: 12)).foregroundStyle(p.muted).lineLimit(2).truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !card.fields.isEmpty {
                let shown = card.fields.prefix(BubbleMetrics.maxFields)
                Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 2) {
                    ForEach(Array(shown.enumerated()), id: \.offset) { _, field in
                        GridRow {
                            Text(field.name)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(p.muted)
                                .frame(height: 16)
                            Text(field.value)
                                .font(.system(size: 12))
                                .lineSpacing(IslandText.spacing(size: 12, lineHeight: 16))
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    if card.fields.count > shown.count {
                        GridRow {
                            Text(verbatim: "")
                            Text(L("+ %lld weitere", card.fields.count - shown.count)).font(.system(size: 12)).foregroundStyle(p.muted)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 8).fill(p.key))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(p.line, lineWidth: 1))
                .padding(.top, 5)
            }
        }
    }
}

/// Vorschau des Screenshots: verkleinert, höchstens 200 × 125 pt, im Kasten wie die Argumente der Rückfrage.
private struct ShotPreview: View {
    let image: NSImage
    let palette: IslandPalette

    static let maxWidth = 200.0, maxHeight = 125.0

    var body: some View {
        let s = image.size
        let scale = min(Self.maxWidth / max(1, s.width), Self.maxHeight / max(1, s.height), 1)
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .frame(width: (s.width * scale).rounded(), height: (s.height * scale).rounded())
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.line, lineWidth: 1))
            .padding(.top, 2)
    }
}

private struct KeyCap: View {
    let label: String
    let palette: IslandPalette
    var color: Color?

    var body: some View {
        Text(label)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(color ?? palette.fg)
            .padding(.horizontal, 6)
            .frame(height: 16)
            .background(RoundedRectangle(cornerRadius: 5).fill(palette.key))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(palette.line, lineWidth: 1))
            .fixedSize()
    }
}

/// Setzt den Inhalt in seiner natürlichen Breite, höchstens `max` (Text bricht dort um); meldet die tatsächliche Größe, damit
/// die Blase so schmal wie ihr Inhalt sein kann.
struct CappedWidth: Layout {
    let max: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let ideal = child.sizeThatFits(.unspecified)
        if ideal.width <= max { return ideal }
        return child.sizeThatFits(ProposedViewSize(width: max, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}
