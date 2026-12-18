import LotseCore
import SwiftUI

/// Einrichtungsschritt „Agenten“ beim ersten Start (Design-Nachtrag Sitzungen, Abschnitt 6): herdr läuft schon mit, je
/// erkanntem Agenten ein Schalter, der die Hooks einrichtet bzw. Lotses eigene wieder entfernt (`NoticesViewModel.changeHooks`).
/// „Fertig“ schließt und führt die Pills einmal vor.
public struct AgentsSetupView: View {
    let model: NoticesViewModel
    /// herdr läuft (Socket da): seine Agenten erscheinen ohne Hooks.
    let herdr: Bool
    let onDone: () -> Void
    let onLater: () -> Void

    public init(model: NoticesViewModel, herdr: Bool, onDone: @escaping () -> Void, onLater: @escaping () -> Void) {
        self.model = model
        self.herdr = herdr
        self.onDone = onDone
        self.onLater = onLater
    }

    public static let size = CGSize(width: 520, height: 390)

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("Agenten")).font(.title2.weight(.semibold))
                Text(L("Lotse zeigt über der Sprechtaste, was deine Coding-Agenten tun: wer auf dich wartet, wer arbeitet, wer fertig ist. Ein Klick springt hin."))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            Form {
                Section {
                    LabeledContent(L("Agenten in herdr")) {
                        Text(herdr ? L("Läuft, Sitzungen erscheinen sofort") : L("Nicht gefunden")).foregroundStyle(.secondary)
                    }
                    if model.hookStates.isEmpty {
                        Text(L("Kein Claude Code, Codex oder pi gefunden.")).foregroundStyle(.secondary)
                    }
                    ForEach(model.hookStates, id: \.agent) { state in
                        Toggle(isOn: Binding(get: { state.status == .on },
                                             set: { model.changeHooks(state.agent, install: $0) })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(state.agent.title)
                                Text(NoticesViewModel.hookStatusText(state.status))
                                    .font(.caption)
                                    .foregroundStyle(state.status == .on || state.status == .off ? Color.secondary : Color.orange)
                            }
                        }
                        .disabled(!Self.canToggle(state.status))
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("Lotse trägt Hooks in die Konfiguration des Agenten ein und sichert die Datei vorher nach %@. Ausschalten entfernt nur Lotses eigene Einträge.",
                               "~/.lotse/backups/hooks"))
                            .foregroundStyle(.secondary)
                        if let message = model.hookMessage { Text(message).foregroundStyle(.secondary) }
                        if let error = model.hookError { FormError(error) }
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button(L("Später")) { onLater() }
                Button(L("Fertig")) { onDone() }.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    /// Einschalten nur, wo es eine Konfiguration gibt und sie lesbar ist.
    static func canToggle(_ status: HookInstaller.Status) -> Bool {
        switch status {
        case .on, .off, .outdated: true
        case .missing, .broken: false
        }
    }
}
