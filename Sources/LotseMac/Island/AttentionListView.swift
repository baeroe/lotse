import AppKit
import LotseCore
import SwiftUI

/// „Das musst du tun“ unter dem Gesicht (Design-Nachtrag Leitstelle, Abschnitt 5): je Eintrag eine Zeile mit Punkt in der
/// Farbe der Art und dem Titel, höchstens vier, dann „+N“. Ein Klick springt zur Sitzung.
struct AttentionListView: View {
    let items: [AttentionItem]
    let hint: String?
    let palette: IslandPalette
    let onItem: ((AttentionItem) -> Void)?
    let onItemFrame: ((String, CGRect?) -> Void)?

    static let width = 420.0, rowHeight = 30.0

    /// Für VoiceOver: je Eintrag sein Titel, dann „+N“.
    static func spoken(_ items: [AttentionItem]) -> [String] {
        let (shown, more) = AttentionList.visible(items)
        return shown.map(\.title) + (more > 0 ? [L("und %lld weitere", more)] : [])
    }

    var body: some View {
        let (shown, more) = AttentionList.visible(items)
        VStack(spacing: 8) {
            if !shown.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(shown) { item in
                        Button { onItem?(item) } label: { AttentionRow(item: item, palette: palette) }
                            .buttonStyle(.plain)
                            .help(item.title)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onItemFrame?(item.id, $0) }
                            .onDisappear { onItemFrame?(item.id, nil) }
                    }
                    if more > 0 {
                        Text(L("und %lld weitere", more))
                            .font(.system(size: 12))
                            .foregroundStyle(palette.muted)
                            .padding(.leading, 27)
                            .frame(height: 22)
                    }
                }
                .padding(6)
                .frame(width: Self.width, alignment: .leading)
                .background(ListBackground(palette: palette, radius: 16))
            }
            if let hint {
                CappedWidth(max: 340) {
                    Text(hint)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.muted)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .fixedSize()
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(ListBackground(palette: palette, radius: 12))
            }
        }
    }
}

/// Eine Zeile: Punkt der Art, Titel (eine Zeile, gekürzt).
struct AttentionRow: View {
    let item: AttentionItem
    let palette: IslandPalette
    var selected = false
    /// Zeile „was geht ab“ darunter (Panel).
    var showsSummary = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            AttentionDot(kind: item.kind, palette: palette)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 12.5, weight: item.kind.waitsForUser ? .semibold : .regular))
                    .foregroundStyle(palette.fg)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if showsSummary, let summary = item.summary {
                    Text(summary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.muted)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, showsSummary && item.summary != nil ? 6 : 0)
        .frame(minHeight: AttentionListView.rowHeight)
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(selected ? palette.accent.opacity(palette.isDark ? 0.22 : 0.16) : .clear)
        }
        .opacity(item.kind == .done || item.kind == .notice ? 0.8 : 1)
        .contentShape(Rectangle())
    }
}

/// Punkt je Art: wartet Bernstein, Fehler Rot, fertig Akzent, Meldung gedämpft.
struct AttentionDot: View {
    let kind: AttentionItem.Kind
    let palette: IslandPalette

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .accessibilityHidden(true)
    }

    private var color: Color {
        switch kind {
        case .permission, .question: palette.amber
        case .error: palette.red
        case .done: palette.accent
        case .notice: palette.muted
        }
    }
}

/// Glas wie die Blase.
struct ListBackground: View {
    let palette: IslandPalette
    let radius: Double

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            shape.fill(palette.glass).shadow(color: palette.shadow, radius: 10, y: 6)
            shape.fill(.ultraThinMaterial)
            shape.fill(palette.glass)
            shape.strokeBorder(palette.line, lineWidth: 1)
        }
    }
}
