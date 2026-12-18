import LotseCore
import SwiftUI

/// Reiter „Skills“: Ordner oben, darunter je Skill ein Schalter mit Beschreibung (ganz im Tooltip); ungültige ausgegraut
/// mit Grund. Liest den Ordner beim Öffnen und auf „Neu laden“.
public struct SkillsTab: View {
    let model: SkillsViewModel
    let active: Bool

    public init(model: SkillsViewModel, active: Bool = true) { self.model = model; self.active = active }

    public var body: some View {
        let rows = model.rows
        Form {
            Section {
                LabeledContent(L("Ordner")) {
                    HStack {
                        Text(model.rootHint).foregroundStyle(.secondary).textSelection(.enabled)
                        Button(L("Neu laden")) { Task { await model.reload() } }
                    }
                }
            } footer: {
                Text(L("Skills zuschalten, die zu Lotse passen; viele Coding-Skills verwirren das lokale Modell. Eine Skill ist ein Ordner mit SKILL.md (Agent-Skills-Standard), auch als Verknüpfung."))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                if rows.isEmpty {
                    Text(L("Keine Skills im Ordner.")).foregroundStyle(.secondary)
                }
                ForEach(rows) { row in
                    // „Prüfen …“ unter dem Schalter, nicht in seiner Beschriftung: dort finge der Schalter den Klick ab.
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle(isOn: Binding(get: { row.enabled }, set: { on in Task { await model.setEnabled(on, for: row) } })) {
                            Text(row.name)
                            // Text statt Label: nur Text wird im Schalter zum Untertitel (Sekundärfarbe, kleiner).
                            if let problem = row.problem {
                                Text("\(Image(systemName: "exclamationmark.triangle.fill")) \(problem)")
                            } else {
                                Text(row.summary).lineLimit(2)
                            }
                            if let link = row.link {
                                Text("\(Image(systemName: "arrow.turn.up.right")) \(L("Verknüpft mit %@", link))").lineLimit(1).truncationMode(.middle)
                            }
                            if let origin = row.origin {
                                Text("\(Image(systemName: "shippingbox")) \(origin.label)").lineLimit(1).truncationMode(.middle)
                            }
                        }
                        .help(row.detail)
                        .disabled(!row.canToggle)
                        .opacity(row.isValid ? 1 : 0.6)
                        if let approval = row.approval {
                            WaitingBadge(approval, review: row.isWaiting ? model.onReview : nil).font(.callout)
                        }
                    }
                }
            } header: {
                Text(model.enabledCount == 1 ? L("1 Skill eingeschaltet") : L("%lld Skills eingeschaltet", model.enabledCount))
            } footer: {
                if let error = model.saveError { FormError(error) }
            }
        }
        .formStyle(.grouped)
        .task(id: active) { if active { await model.reload() } }
    }
}
