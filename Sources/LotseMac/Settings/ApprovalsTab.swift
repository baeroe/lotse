import LotseCore
import SwiftUI

/// Reiter „Rückfragen“: Modus (Alles fragen, Auto, Bypass) und das Modell des Prüfers (Freiheit-Design A3). Bypass fragt
/// vorher nach.
public struct ApprovalsTab: View {
    let model: SettingsViewModel
    @State private var confirmBypass = false

    public init(model: SettingsViewModel) { self.model = model }

    private var level: Binding<ApprovalLevel> {
        Binding(get: { model.settings.approvals.level }, set: { value in
            if value == .bypass, model.settings.approvals.level != .bypass {
                confirmBypass = true
            } else {
                Task { await model.selectLevel(value) }
            }
        })
    }

    /// Leer = wie das Hauptmodell.
    private var judge: Binding<String> {
        Binding(get: { model.settings.approvals.judge?.id ?? "" },
                set: { value in Task { await model.setJudge(value.isEmpty ? nil : value) } })
    }

    /// Warnung vor dem Einschalten von „Bypass“.
    static var bypassWarning: String {
        L("Lotse führt dann alles ohne Rückfrage und ohne Prüfer aus, auch nachdem es Mails, Webseiten oder andere fremde Inhalte gelesen hat. Eingeschleuste Anweisungen könnten so Daten verschicken. Gesperrt bleiben nur Geheimnisse wie SSH-Schlüssel und Passwörter.")
    }

    public var body: some View {
        let current = model.settings.approvals.level
        Form {
            Section {
                Picker(L("Modus"), selection: level) {
                    ForEach(ApprovalLevel.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(current.detail).foregroundStyle(.secondary)
                    if let error = model.saveError { FormError(error) }
                }
            }
            Section {
                Picker(selection: judge) {
                    Text(L("Wie das Hauptmodell")).tag("")
                    ForEach(model.modelChoices.filter(\.installed)) { Text($0.name).tag($0.name) }
                    if let id = model.settings.approvals.judge?.id, !model.modelChoices.contains(where: { $0.name == id && $0.installed }) {
                        Text(L("%@ (nicht installiert)", id)).tag(id)
                    }
                } label: {
                    Text(L("Prüfer-Modell"))
                    Text(L("Ohne Nachdenken. Sieht nur, was du gesagt hast, und die geplante Aktion – nie Mails, Webseiten oder Bildschirm."))
                }
                .pickerStyle(.menu)
            } header: {
                Text(L("Prüfer"))
            }
            .disabled(current != .auto)
        }
        .formStyle(.grouped)
        .onAppear { Task { await model.reload() } }
        .alert(L("Bypass einschalten?"), isPresented: $confirmBypass) {
            Button(L("Bypass einschalten"), role: .destructive) { Task { await model.selectLevel(.bypass) } }
            Button(L("Abbrechen"), role: .cancel) {}
        } message: {
            Text(Self.bypassWarning)
        }
    }
}
