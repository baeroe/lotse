import LotseCore
import SwiftUI

/// Reiter „Pakete“ (wie herdr-Plugins): oben Installieren aus einer Quelle, darunter die installierten Pakete mit Herkunft,
/// Teilen und Zustand, „Aktualisieren“ und „Entfernen“; unten die Suche auf GitHub (nur auf Klick). Liest beim Öffnen neu.
public struct PacksTab: View {
    @Bindable var model: PacksViewModel
    let active: Bool
    @State private var removing: String?

    public init(model: PacksViewModel, active: Bool = true) { self.model = model; self.active = active }

    public var body: some View {
        Form {
            Section {
                LabeledContent(L("Quelle")) {
                    HStack {
                        TextField(L("Quelle"), text: $model.source, prompt: Text(verbatim: "github:user/repo"))
                            .labelsHidden()
                            .onSubmit { Task { await model.install() } }
                        Button(L("Installieren")) { Task { await model.install() } }.disabled(!model.canInstall)
                    }
                }
            } header: {
                Text(L("Paket installieren"))
            } footer: {
                Text(L("Ein Paket ist ein Git-Repo mit lotse-pack.json (Tools, Skills, MCP-Server) oder nur mit Skills: github:user/repo, eine https- oder file-Adresse oder ein lokaler Ordner. Lotse legt es auf einen Commit fest; nichts davon läuft, bevor du es bestätigt hast."))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.busy != nil || model.message != nil {
                Section { status }
            }
            Section {
                if model.rows.isEmpty {
                    Text(L("Keine Pakete installiert.")).foregroundStyle(.secondary)
                }
                ForEach(model.rows) { row in pack(row) }
            } header: {
                Text(model.rows.isEmpty ? L("Installierte Pakete") : model.rows.count == 1 ? L("1 Paket installiert")
                    : L("%lld Pakete installiert", model.rows.count))
            } footer: {
                if !model.rows.isEmpty {
                    HStack {
                        Spacer()
                        Button(L("Alle aktualisieren")) { Task { await model.update() } }.disabled(model.busy != nil)
                    }
                }
            }
            Section {
                HStack {
                    TextField(L("Suchen"), text: $model.query, prompt: Text(L("z. B. Wetter")))
                        .labelsHidden()
                        .onSubmit { Task { await model.search() } }
                    Button(L("Suchen …")) { Task { await model.search() } }.disabled(model.busy != nil)
                }
                if model.searched, model.hits.isEmpty {
                    Text(L("Keine Pakete gefunden.")).foregroundStyle(.secondary)
                }
                ForEach(model.hits) { hit in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(hit.fullName)
                                Text("\(Image(systemName: "star")) \(hit.stars)").foregroundStyle(.secondary).monospacedDigit()
                                    .accessibilityLabel(L("%lld Sterne", hit.stars))
                            }
                            if !hit.description.isEmpty {
                                Text(hit.description).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                        Spacer()
                        Button(L("Installieren")) { Task { await model.install(hit.source) } }.disabled(model.busy != nil)
                    }
                }
            } header: {
                Text(L("Pakete finden"))
            } footer: {
                Text(L("Sucht auf GitHub nach Repos mit dem Thema „lotse-pack“. Lotse fragt GitHub nur, wenn du auf „Suchen“ klickst."))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .task(id: active) { if active { await model.reload() } }
        .confirmationDialog(L("„%@“ entfernen?", removing ?? ""), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button(L("Entfernen"), role: .destructive) {
                if let name = removing { Task { await model.uninstall(name) } }
                removing = nil
            }
            Button(ApprovalTexts.cancel, role: .cancel) { removing = nil }
        } message: {
            Text(L("Unveränderte Teile werden sofort gelöscht; was du seit dem Installieren geändert hast, bleibt stehen."))
        }
    }

    @ViewBuilder private var status: some View {
        if let busy = model.busy {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(busy).foregroundStyle(.secondary)
            }
        } else if let message = model.message {
            if model.messageIsError { FormError(message) } else {
                Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
    }

    private func pack(_ row: PacksViewModel.Row) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(row.name).font(.body.weight(.medium))
                Text(row.version).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button(row.linked ? L("Neu einlesen") : L("Aktualisieren")) { Task { await model.update(row.name) } }
                    .disabled(model.busy != nil)
                Button(L("Entfernen")) { removing = row.name }.disabled(model.busy != nil)
            }
            Text(row.description).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            Group {
                Text("\(Image(systemName: row.linked ? "arrow.turn.up.right" : "shippingbox")) \(row.origin)")
                    .lineLimit(1).truncationMode(.middle).help(row.origin).textSelection(.enabled)
                Text(row.parts).lineLimit(2)
                switch row.status {
                case .active: Text("\(Image(systemName: "checkmark.seal")) \(L("Aktiv"))")
                case .waiting(let n):
                    WaitingBadge(n == 1 ? L("1 Teil wartet auf Bestätigung") : L("%lld Teile warten auf Bestätigung", n), review: model.onReview)
                case .attention(let text): Text("\(Image(systemName: "exclamationmark.circle")) \(text)").foregroundStyle(.orange)
                }
            }
            .font(.callout).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}
