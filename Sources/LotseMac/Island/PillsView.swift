import AppKit
import LotseCore
import SwiftUI

/// Pills der Agenten-Sitzungen unter dem Gesicht (Design-Nachtrag Sitzungen, Insel-Entwurf „Pills“): je Sitzung Zeichen des
/// Agenten, kurzer Name und Farbe des Zustands; wartende zuerst und leuchtend, fertige blass. Höchstens sechs, dann „+N“.
/// Reihen zentriert, höchstens so breit wie die Blase. Ein Klick springt zur Sitzung.
struct PillsView: View {
    let sessions: [AgentSession]
    let hint: String?
    let palette: IslandPalette
    let onPill: ((AgentSession) -> Void)?
    let onPillFrame: ((String, CGRect?) -> Void)?

    /// Breiter als die Blase (420), damit drei lange Namen in eine Reihe passen; das Panel ist 640 breit.
    static let height = 26.0, spacing = 6.0, maxWidth = 540.0

    var body: some View {
        let (shown, more) = SessionPills.visible(sessions)
        VStack(spacing: 8) {
            if !shown.isEmpty {
                CenteredRows(maxWidth: Self.maxWidth, spacing: Self.spacing) {
                    ForEach(shown) { session in
                        Button { onPill?(session) } label: { PillLabel(session: session, palette: palette) }
                            .buttonStyle(.plain)
                            .help(SessionPills.spoken(session))
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onPillFrame?(session.id, $0) }
                            .onDisappear { onPillFrame?(session.id, nil) }
                    }
                    if more > 0 {
                        Text(verbatim: "+\(more)")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.muted)
                            .padding(.horizontal, 10)
                            .frame(height: Self.height)
                            .background(PillBackground(palette: palette, tint: nil))
                    }
                }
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
                    .background(PillBackground(palette: palette, tint: nil, radius: 12))
            }
        }
    }
}

/// Inhalt einer Pill: Punkt in der Farbe des Zustands, Zeichen des Agenten, kurzer Name.
private struct PillLabel: View {
    let session: AgentSession
    let palette: IslandPalette

    var body: some View {
        let p = palette
        let waiting = session.state == .waiting
        HStack(spacing: 6) {
            StateDot(state: session.state, palette: p)
            AgentGlyph(agent: session.agent).foregroundStyle(p.muted)
            Text(SessionPills.shortName(session.name))
                .font(.system(size: 12, weight: waiting ? .semibold : .medium))
                .foregroundStyle(p.fg)
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.leading, 9)
        .padding(.trailing, 11)
        .frame(height: PillsView.height)
        .background(PillBackground(palette: p, tint: waiting ? p.amber : nil))
        .opacity(session.state == .done ? 0.55 : 1)
        .contentShape(Capsule())
    }
}

/// Glas wie die Blase; wartende mit Rand und Schein in Bernstein.
private struct PillBackground: View {
    let palette: IslandPalette
    let tint: Color?
    var radius: Double? = nil

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius ?? PillsView.height / 2, style: .continuous)
        ZStack {
            shape.fill(palette.glass).shadow(color: tint?.opacity(0.55) ?? palette.shadow, radius: tint == nil ? 10 : 9, y: tint == nil ? 6 : 0)
            shape.fill(.ultraThinMaterial)
            shape.fill(palette.glass)
            if let tint { shape.fill(tint.opacity(palette.isDark ? 0.16 : 0.12)) }
            shape.strokeBorder(tint ?? palette.line, lineWidth: tint == nil ? 1 : 1.5)
        }
    }
}

/// Punkt des Zustands: wartet Bernstein, arbeitet Akzent, fertig Akzent (die Pill ist blass), bereit gedämpft, unbekannt Ring.
private struct StateDot: View {
    let state: AgentSession.State
    let palette: IslandPalette

    var body: some View {
        Group {
            switch state {
            case .waiting: Circle().fill(palette.amber)
            case .working: Circle().fill(palette.accent)
            case .done: Circle().fill(palette.accent.opacity(0.8))
            case .idle: Circle().fill(palette.muted)
            case .unknown: Circle().strokeBorder(palette.muted, lineWidth: 1.5)
            }
        }
        .frame(width: 7, height: 7)
        .accessibilityHidden(true)
    }
}

/// Zeichen je Agent (SF Symbol bzw. „π“); unbekannte bekommen ein Terminal.
struct AgentGlyph: View {
    let agent: String

    var body: some View {
        Group {
            switch agent {
            case "pi": Text(verbatim: "π").font(.system(size: 12, weight: .semibold))
            case "claude": Image(systemName: "asterisk").font(.system(size: 10, weight: .bold))
            case "codex": Image(systemName: "chevron.left.forwardslash.chevron.right").font(.system(size: 9, weight: .bold))
            default: Image(systemName: "terminal").font(.system(size: 10, weight: .medium))
            }
        }
        .frame(width: 12)
        .accessibilityHidden(true)
    }
}

/// Reihen mit festem Abstand, jede zentriert, höchstens `maxWidth` breit.
struct CenteredRows: Layout {
    let maxWidth: Double
    let spacing: Double

    private func rows(_ subviews: Subviews) -> [[(Int, CGSize)]] {
        var rows: [[(Int, CGSize)]] = [[]]
        var width = 0.0
        for (i, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            let needed = rows[rows.count - 1].isEmpty ? size.width : width + spacing + size.width
            if needed > maxWidth, !rows[rows.count - 1].isEmpty {
                rows.append([(i, size)])
                width = size.width
            } else {
                rows[rows.count - 1].append((i, size))
                width = needed
            }
        }
        return rows
    }

    private static func width(_ row: [(Int, CGSize)], spacing: Double) -> Double {
        row.map(\.1.width).reduce(0, +) + spacing * Double(max(0, row.count - 1))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(subviews)
        let width = rows.map { Self.width($0, spacing: spacing) }.max() ?? 0
        let height = rows.map { $0.map(\.1.height).max() ?? 0 }.reduce(0, +) + spacing * Double(max(0, rows.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(subviews) {
            var x = bounds.midX - Self.width(row, spacing: spacing) / 2
            let height = row.map(\.1.height).max() ?? 0
            for (i, size) in row {
                subviews[i].place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += height + spacing
        }
    }
}
