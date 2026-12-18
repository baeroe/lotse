import AppKit
import LotseCore
import SwiftUI

public struct GeneralTab: View {
    let model: SettingsViewModel
    let loginItem: LoginItemModel
    @FocusState private var instructionsFocused: Bool
    /// Cloud-Modell-ID im Eingabefeld, gilt erst mit Return, Verlassen des Felds oder Wahl aus der Liste.
    @State private var cloudModelDraft = ""
    @FocusState private var cloudModelFocused: Bool
    /// Neuer API-Schlüssel, nur bis „Setzen“; wird nie angezeigt oder gespeichert außer im Schlüsselbund.
    @State private var apiKeyDraft = ""

    public init(model: SettingsViewModel, loginItem: LoginItemModel) {
        self.model = model
        self.loginItem = loginItem
    }

    /// Stand kommt von macOS, nicht aus settings.json.
    private var launchAtLogin: Binding<Bool> {
        Binding(get: { loginItem.isOn }, set: { loginItem.setEnabled($0) })
    }

    private var instructions: Binding<String> {
        Binding(get: { model.instructionsDraft }, set: { model.instructionsDraft = $0 })
    }

    private func bind<T>(_ keyPath: WritableKeyPath<LotseCore.Settings, T>) -> Binding<T> {
        Binding(get: { model.settings[keyPath: keyPath] }, set: { value in Task { await model.update { $0[keyPath: keyPath] = value } } })
    }

    private var language: Binding<AppLanguage> {
        Binding(get: { model.settings.appLanguage }, set: { value in Task { await model.setLanguage(value) } })
    }

    private var mainModel: Binding<String> {
        Binding(get: { model.settings.model(for: .main) }, set: { name in Task { await model.setModel(name, for: .main) } })
    }

    private var provider: Binding<ModelProvider> {
        Binding(get: { model.settings.model.provider }, set: { value in Task { await model.setProvider(value) } })
    }

    public var body: some View {
        Form {
            Section {
                Toggle(L("Bei der Anmeldung starten"), isOn: launchAtLogin)
            } footer: {
                if loginItem.state == .requiresApproval || loginItem.error != nil {
                    VStack(alignment: .leading, spacing: 4) {
                        if loginItem.state == .requiresApproval {
                            HStack(alignment: .firstTextBaseline) {
                                Text(L("macOS wartet auf deine Freigabe unter Anmeldeobjekte."))
                                    .foregroundStyle(.orange)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer()
                                Button(L("Anmeldeobjekte öffnen …")) { loginItem.openSystemSettings() }
                            }
                        }
                        if let error = loginItem.error { FormError(error) }
                    }
                }
            }
            Section {
                Picker(L("Anbieter"), selection: provider) {
                    ForEach(ModelProvider.allCases, id: \.self) { p in
                        Text(p.isCloud ? p.displayName : L("%@ (lokal)", p.displayName)).tag(p)
                    }
                }
                .pickerStyle(.menu)
                if model.settings.model.provider.isCloud {
                    cloudModel
                    apiKey(model.settings.model.provider)
                } else {
                    ollamaModel
                }
                Picker(L("Nachdenken"), selection: bind(\.think)) {
                    ForEach(SettingsViewModel.thinkChoices(current: model.settings.think), id: \.self) { Text(SettingsViewModel.thinkLabel($0)).tag($0) }
                }
                .pickerStyle(.menu)
            } header: {
                Text(L("Modell"))
            } footer: {
                VStack(alignment: .leading, spacing: 2) {
                    if let error = model.modelsError { FormError(error) }
                    if let error = model.apiKeyError { FormError(error) }
                    Text(ApprovalTexts.cloudLeavesMac)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Section {
                LabeledContent(L("Sprechtaste")) {
                    HStack {
                        let recording = model.isRecordingKey && model.recordingTarget == .pushToTalk
                        Text(recording ? L("Taste drücken …") : model.settings.pushToTalkKey.displayName)
                            .foregroundStyle(recording ? .secondary : .primary)
                        Button(recording ? L("Abbrechen") : L("Aufnehmen")) {
                            recording ? model.stopRecordingKey() : model.startRecordingKey()
                        }
                        .disabled(model.isRecordingKey && !recording)
                    }
                }
                Picker(L("Sprache"), selection: language) {
                    ForEach(AppLanguage.allCases, id: \.self) { Text(verbatim: $0.nativeName).tag($0) }
                }
                .pickerStyle(.menu)
            } header: {
                Text(L("Sprechen"))
            } footer: {
                VStack(alignment: .leading, spacing: 2) {
                    if model.recordingTarget == .pushToTalk, let error = model.keyError { FormError(error) }
                    Text(L("Die Sprache gilt für Antworten, Spracherkennung und Stimme ab dem nächsten Auftrag."))
                        .foregroundStyle(.secondary)
                    if model.settings.appLanguage != model.uiLanguage {
                        Text(L10n.string("Die Oberfläche wechselt nach dem Neustart von Lotse.", language: model.settings.appLanguage))
                            .foregroundStyle(.orange)
                    }
                }
            }
            Section {
                TextField(L("Ankündigung (ms)"), value: bind(\.announceMs), format: .number)
            } header: {
                Text(L("Ausgabe"))
            } footer: {
                Text(L("Spracherkennung und Vorlesen stellst du im Reiter „Stimme“ ein.")).foregroundStyle(.secondary)
            }
            Section {
                TextEditor(text: instructions)
                    .font(.body)
                    .frame(minHeight: 70)
                    .focused($instructionsFocused)
                    .accessibilityLabel(L("Eigene Anweisungen"))
                    .onChange(of: instructionsFocused) { if !instructionsFocused { commitInstructions() } }
            } header: {
                Text(L("Eigene Anweisungen"))
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(L("Ergänzen Lotses Grundregeln, ersetzen sie nicht. Zum Beispiel: „Sprich mich mit Vornamen an.“"))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Text(verbatim: "\(model.instructionsDraft.count)/\(InstructionsSource.maxCharacters)")
                            .monospacedDigit().foregroundStyle(.secondary)
                            .accessibilityLabel(L("%lld von %lld Zeichen", model.instructionsDraft.count, InstructionsSource.maxCharacters))
                        Button(L("Sichern"), action: commitInstructions).disabled(model.instructionsDraft == model.instructions)
                    }
                    if let error = model.saveError { FormError(error) }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            loginItem.refresh()
            Task { await model.reload() }
        }
        // In den Systemeinstellungen geändert: beim Zurückkommen neu lesen.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in loginItem.refresh() }
        // Sonst bliebe der Tasten-Abgriff ruhig, solange niemand ins Fenster zurückkommt.
        .onDisappear { model.stopRecordingKey() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in model.stopRecordingKey() }
        .onDisappear(perform: commitInstructions)
    }

    private func commitInstructions() { Task { await model.commitInstructions() } }

    /// Installierte Ollama-Modelle samt Aktualisieren.
    private var ollamaModel: some View {
        LabeledContent(L("Hauptmodell")) {
            HStack(spacing: 6) {
                Picker(L("Hauptmodell"), selection: mainModel) {
                    ForEach(model.modelChoices) { choice in
                        Text(choice.installed ? choice.name : L("%@ (nicht installiert)", choice.name)).tag(choice.name)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                Button { Task { await model.refreshModels() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help(L("Modelle aktualisieren"))
                    .accessibilityLabel(L("Modelle aktualisieren"))
            }
        }
    }

    /// Cloud-Modell: freie ID oder eine der bekannten aus der Liste.
    private var cloudModel: some View {
        LabeledContent(L("Hauptmodell")) {
            HStack(spacing: 6) {
                TextField(L("Modell-ID"), text: $cloudModelDraft)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                    .focused($cloudModelFocused)
                    .onSubmit(commitCloudModel)
                    .onChange(of: cloudModelFocused) { if !cloudModelFocused { commitCloudModel() } }
                Menu {
                    ForEach(model.settings.model.provider.knownModels, id: \.self) { id in
                        Button(id) { cloudModelDraft = id; commitCloudModel() }
                    }
                } label: { Image(systemName: "chevron.down") }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(L("Bekannte Modelle"))
                    .accessibilityLabel(L("Bekannte Modelle"))
            }
        }
        .onAppear { cloudModelDraft = model.settings.model.id }
        .onChange(of: model.settings.model) { cloudModelDraft = model.settings.model.id }
    }

    /// Schlüssel-Status mit Löschen, darunter ein Feld zum Setzen oder Ersetzen (Schlüsselbund, Dienst `dev.hauss.lotse`).
    @ViewBuilder private func apiKey(_ provider: ModelProvider) -> some View {
        let present = model.keyStatus[provider] == true
        LabeledContent(L("API-Schlüssel")) {
            HStack(spacing: 6) {
                Text(present ? L("Schlüssel gesetzt") : L("Schlüssel fehlt"))
                    .foregroundStyle(present ? Color.secondary : Color.orange)
                if present {
                    Button(L("Löschen"), role: .destructive) { model.deleteAPIKey(for: provider) }
                }
            }
        }
        LabeledContent(L("Neuer Schlüssel")) {
            HStack(spacing: 6) {
                SecureField(L("Neuer Schlüssel"), text: $apiKeyDraft)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                    .onSubmit { setAPIKey(provider) }
                Button(present ? L("Ersetzen") : L("Setzen")) { setAPIKey(provider) }
                    .disabled(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func commitCloudModel() { Task { await model.setCloudModel(cloudModelDraft) } }

    private func setAPIKey(_ provider: ModelProvider) {
        model.setAPIKey(apiKeyDraft, for: provider)
        apiKeyDraft = ""
    }
}
