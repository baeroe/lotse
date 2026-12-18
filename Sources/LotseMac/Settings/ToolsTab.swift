import LotseCore
import SwiftUI

/// Reiter „Tools“ (wie „Skills“): Ordner oben mit „Neu laden“ und „Neues Tool…“, darunter je Tool ein Schalter mit
/// Beschreibung, Argumenten, Verhalten und Status; ungültige ausgegraut mit Grund. Liest beim Öffnen und auf Knopfdruck neu.
public struct ToolsTab: View {
    let model: ToolsViewModel
    let active: Bool

    public init(model: ToolsViewModel, active: Bool = true) { self.model = model; self.active = active }

    public var body: some View {
        let rows = model.rows
        Form {
            Section {
                Toggle(isOn: Binding(get: { model.shellOn }, set: { on in Task { await model.setShell(on) } })) {
                    Text(L("Shell"))
                    Text(L("Befehle in einer Sandbox: lesen überall außer Geheimnissen, schreiben frei nur im Scratchpad, auf Schreibtisch, Downloads und Dokumente nur neue Dateien, nichts löschen oder überschreiben. Internet nur, wenn der Befehl es anfordert; nach Fremdinhalt fragt Lotse dafür nach."))
                }
            } header: {
                Text(L("Eingebaut"))
            }
            Section {
                LabeledContent(L("Ordner")) {
                    HStack {
                        Text(model.rootHint).foregroundStyle(.secondary).textSelection(.enabled)
                        Button(L("Neu laden")) { Task { await model.reload() } }
                    }
                }
            } footer: {
                Text(L("Ein Tool ist ein Ordner mit TOOL.md (Beschreibung und Argumente) und einem ausführbaren Skript. Das Modell füllt nur die Argumente aus; jede Änderung am Ordner bestätigst du, bevor das Tool läuft."))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                if rows.isEmpty {
                    Text(L("Keine Tools im Ordner.")).foregroundStyle(.secondary)
                }
                ForEach(rows) { row in
                    // Knöpfe unter dem Schalter, nicht in seiner Beschriftung: dort finge der Schalter den Klick ab.
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle(isOn: Binding(get: { row.isOn }, set: { on in Task { await model.setEnabled(on, for: row) } })) {
                            Text(row.name)
                            // Text statt Label: nur Text wird im Schalter zum Untertitel (Sekundärfarbe, kleiner).
                            if case .invalid(let reason) = row.status {
                                Text("\(Image(systemName: "exclamationmark.triangle.fill")) \(reason)")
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
                        details(row).font(.callout).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text(model.activeCount == 1 ? L("1 Tool aktiv") : L("%lld Tools aktiv", model.activeCount))
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Spacer()
                        Button(L("Neues Tool …")) { Task { await model.createTool() } }
                            .help(L("Legt eine Vorlage an (ein Würfel ohne Netz) und zeigt sie im Finder. Sie wartet auf deine Bestätigung."))
                    }
                    if let error = model.saveError { FormError(error) }
                }
            }
        }
        .formStyle(.grouped)
        .task(id: active) { if active { await model.reload() } }
    }

    @ViewBuilder private func details(_ row: ToolsViewModel.Row) -> some View {
        if !row.arguments.isEmpty {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(row.arguments, id: \.self) { Text($0).lineLimit(1).truncationMode(.tail).help($0) }
            }
        }
        if !row.behavior.isEmpty { Text(row.behavior) }
        if let collision = row.collision {
            Text("\(Image(systemName: "exclamationmark.circle")) \(collision)").foregroundStyle(.orange)
        }
        HStack(spacing: 12) {
            switch row.status {
            case .approved:
                Text("\(Image(systemName: "checkmark.seal")) \(row.statusText)")
            case .waiting:
                WaitingBadge(row.statusText, review: model.onReview)
            case .invalid:
                EmptyView()
            }
            Button(L("Im Finder zeigen")) { model.showInFinder(row) }.buttonStyle(.link)
        }
    }
}
