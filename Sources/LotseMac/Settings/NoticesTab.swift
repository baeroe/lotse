import LotseCore
import SwiftUI

/// Reiter „Meldungen“: was Lotse von außen anzeigt (Agenten, `Lotse notify`, ntfy) und wie. Meldungen starten nie einen Zug.
public struct NoticesTab: View {
    let model: NoticesViewModel
    @State private var server = ""
    @State private var topic = ""
    @State private var tokenDraft = ""
    private enum Field { case server, topic }
    @FocusState private var focus: Field?

    public init(model: NoticesViewModel) { self.model = model }

    private func toggle(_ get: @escaping (NoticeSettings) -> Bool, _ set: @escaping (inout NoticeSettings, Bool) -> Void) -> Binding<Bool> {
        Binding(get: { get(model.notices) }, set: { v in Task { await model.update { set(&$0, v) } } })
    }

    /// Kürzel für das Panel „Das musst du tun“: aufnehmen oder ausschalten.
    private var listKeyRow: some View {
        let settings = model.settingsModel
        let recording = settings.isRecordingKey && settings.recordingTarget == .list
        return VStack(alignment: .leading, spacing: 4) {
            LabeledContent(L("Liste mit Fokus öffnen")) {
                HStack {
                    Text(recording ? L("Taste drücken …") : model.sessions.listKey?.displayName ?? L("Aus"))
                        .foregroundStyle(recording || model.sessions.listKey == nil ? .secondary : .primary)
                    Button(recording ? L("Abbrechen") : L("Aufnehmen")) {
                        recording ? settings.stopRecordingKey() : settings.startRecordingKey(.list)
                    }
                    .disabled(settings.isRecordingKey && !recording)
                    if model.sessions.listKey != nil, !recording {
                        Button(L("Aus")) { Task { await model.updateSessions { $0.listKey = nil } } }
                    }
                }
            }
            if recording, let error = settings.keyError { FormError(error) }
        }
    }

    public var body: some View {
        Form {
            agentsSection
            Section {
                Toggle(L("Wartet auf dich (dringend)"), isOn: toggle({ $0.agents.waiting }, { $0.agents.waiting = $1 }))
                Toggle(L("Ist fertig"), isOn: toggle({ $0.agents.done }, { $0.agents.done = $1 }))
                Toggle(L("Liste beim Halten der Sprechtaste"), isOn: sessionToggle({ $0.list }, { $0.list = $1 }))
                listKeyRow
            } header: {
                Text(L("Melden und anzeigen"))
            } footer: {
                Text(L("Gilt für jeden erkannten Agenten, egal über welchen Weg."))
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle(L("Befehl „Lotse notify“"), isOn: toggle({ $0.notify.enabled }, { $0.notify.enabled = $1 }))
            } header: {
                Text(L("Eigene Skripte"))
            } footer: {
                Text(L("Meldungen werden nur angezeigt: Lotse startet dafür nie das Modell oder ein Werkzeug. Beispiel: %@",
                       "Lotse notify --title Build --text ok"))
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle(L("Meldungen von ntfy"), isOn: toggle({ $0.ntfy.enabled }, { $0.ntfy.enabled = $1 }))
                TextField(L("Server"), text: $server, prompt: Text(verbatim: "https://ntfy.sh"))
                    .focused($focus, equals: .server)
                    .onSubmit { commit() }
                TextField(L("Topic"), text: $topic, prompt: Text(verbatim: "lotse"))
                    .focused($focus, equals: .topic)
                    .onSubmit { commit() }
                LabeledContent(L("Token")) {
                    HStack(spacing: 6) {
                        Text(model.hasToken ? L("Token gesetzt") : L("Kein Token")).foregroundStyle(.secondary)
                        if model.hasToken { Button(L("Löschen"), role: .destructive) { model.deleteToken() } }
                        SecureField(L("Neuer Token"), text: $tokenDraft)
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 180)
                            .onSubmit { setToken() }
                        Button(model.hasToken ? L("Ersetzen") : L("Setzen")) { setToken() }
                            .disabled(tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            } header: {
                Text(L("ntfy"))
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if let waiting = model.feedWaiting {
                        WaitingBadge(ApprovalTexts.noticeFeedQuestion(waiting), review: model.onReview)
                    }
                    if model.ntfyIncomplete { Text(L("Server und Topic fehlen: es wird nichts abonniert.")).foregroundStyle(.orange) }
                    Text(L("Lotse abonniert das Topic und zeigt neue Nachrichten an. Der Token (Secret %@) geht nur an diesen Server.",
                           NtfyFeed.tokenName))
                        .foregroundStyle(.secondary)
                    if let error = model.ntfyError { FormError(error) }
                    if let error = model.tokenError { FormError(error) }
                }
            }
            Section {
                Picker(L("Zeigen"), selection: Binding(get: { model.notices.minPriority },
                                                       set: { p in Task { await model.update { $0.minPriority = p } } })) {
                    ForEach(1...5, id: \.self) { Text(NoticesViewModel.priorityTitle($0)).tag($0) }
                }
                .pickerStyle(.menu)
                soundPicker(L("Ton"), urgent: false)
                soundPicker(L("Ton bei dringenden"), urgent: true)
                Toggle(L("Meldungen vorlesen"), isOn: toggle({ $0.speak }, { $0.speak = $1 }))
                HStack {
                    Spacer()
                    Button(L("Probe-Meldung zeigen")) { model.onTest?() }
                }
            } header: {
                Text(L("Anzeige"))
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("Dringende (Priorität 4 und 5) bleiben im Menü „Meldungen“, bis du sie abhakst; solange zeigt das Zeichen in der Menüleiste einen Punkt."))
                        .foregroundStyle(.secondary)
                    if let error = model.saveError { FormError(error) }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            sync()
            Task { await model.reload() }
        }
        .onChange(of: model.notices.ntfy) { sync() }
        .onChange(of: focus) { old, _ in if old != nil { commit() } }
        .onDisappear { if focus != nil { commit() } }
    }

    private func sessionToggle(_ get: @escaping (SessionSettings) -> Bool, _ set: @escaping (inout SessionSettings, Bool) -> Void) -> Binding<Bool> {
        Binding(get: { get(model.sessions) }, set: { v in Task { await model.updateSessions { set(&$0, v) } } })
    }

    /// Abschnitt „Agenten“ (Design-Nachtrag Leitstelle): Sitzungen an/aus, Hooks für Claude Code einrichten.
    private var agentsSection: some View {
        Section {
            Toggle(L("Claude-Code-Sitzungen"), isOn: sessionToggle({ $0.enabled }, { $0.enabled = $1 }))
            if model.hookStates.isEmpty {
                Text(L("Claude Code nicht gefunden.")).foregroundStyle(.secondary)
            }
            ForEach(model.hookStates, id: \.agent) { state in
                LabeledContent(state.agent.title) {
                    HStack(spacing: 6) {
                        Text(NoticesViewModel.hookStatusText(state.status))
                            .foregroundStyle(state.status == .on ? Color.secondary : Color.orange)
                            .lineLimit(2)
                        if model.canChangeHooks {
                            switch state.status {
                            case .on:
                                Button(L("Entfernen")) { model.changeHooks(state.agent, install: false) }
                            case .off, .outdated:
                                Button(L("Einrichten")) { model.changeHooks(state.agent, install: true) }
                                if state.status == .outdated { Button(L("Entfernen")) { model.changeHooks(state.agent, install: false) } }
                            case .missing, .broken:
                                EmptyView()
                            }
                        }
                    }
                }
            }
        } header: {
            Text(L("Claude Code"))
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(model.hookStates.flatMap(\.notes), id: \.message) { Text($0.localized).foregroundStyle(.secondary) }
                if let message = model.hookMessage { Text(message).foregroundStyle(.secondary) }
                if let error = model.hookError { FormError(error) }
                Text(L("Lotse liest die laufenden Sitzungen über „claude agents“. Mit Hooks sieht Lotse auch, was genau ansteht, und du kannst Freigaben und Fragen von hier beantworten. Vor jeder Änderung sichert Lotse die Datei nach %@; Entfernen nimmt nur Lotses eigene Einträge weg.",
                       "~/.lotse/backups/hooks"))
                    .foregroundStyle(.secondary)
                Text(L("Gerade bekannt: %lld Sitzungen. Namen von Sitzungen kommen von außen und lösen nie etwas aus.", model.knownSessions))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func soundPicker(_ title: String, urgent: Bool) -> some View {
        Picker(title, selection: Binding(get: { urgent ? model.notices.urgentSound : model.notices.sound },
                                         set: { name in Task { await model.setSound(name, urgent: urgent) } })) {
            Text(L("Kein Ton")).tag("")
            ForEach(model.soundChoices, id: \.self) { Text(verbatim: $0).tag($0) }
            let current = urgent ? model.notices.urgentSound : model.notices.sound
            if !current.isEmpty, !model.soundChoices.contains(current) { Text(verbatim: current).tag(current) }
        }
        .pickerStyle(.menu)
    }

    private func sync() {
        if focus != .server { server = model.notices.ntfy.server }
        if focus != .topic { topic = model.notices.ntfy.topic }
    }

    private func commit() {
        guard server != model.notices.ntfy.server || topic != model.notices.ntfy.topic else { return }
        Task { await model.setNtfy(server: server, topic: topic) }
    }

    private func setToken() {
        model.setToken(tokenDraft)
        tokenDraft = ""
    }
}
