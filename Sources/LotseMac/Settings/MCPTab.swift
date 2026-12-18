import SwiftUI
import LotseCore

public struct MCPTab: View {
    let model: MCPSettingsViewModel
    /// Falsch, sobald das Fenster zu ist: das Fenster wird nur versteckt, die Ansicht lebt weiter.
    let active: Bool
    @State private var selected: String?
    @State private var editing: Editing?
    @State private var confirmDelete = false
    @State private var addingSecret = false
    @State private var selectedSecret: String?

    struct Editing: Identifiable {
        let id = UUID()
        var draft: MCPServerDraft
        var replacing: String?
        /// Tool-Namen des verbundenen Servers, vor dem Öffnen geladen.
        var tools: [String] = []
    }

    public init(model: MCPSettingsViewModel, active: Bool = true) { self.model = model; self.active = active }

    /// Gleiches Blatt wie im Fenster, z. B. für `--render-shots`.
    public static func editor(model: MCPSettingsViewModel, draft: MCPServerDraft, replacing: String?, tools: [String],
                              search: String = "") -> some View {
        MCPEditor(model: model, item: Editing(draft: draft, replacing: replacing, tools: tools), close: {}, search: search)
    }

    private struct Poll: Equatable { var active: Bool; var connecting: Bool }
    private var poll: Poll { Poll(active: active, connecting: model.fileError == nil && model.rows.contains(where: \.isConnecting)) }

    public var body: some View {
        Form {
            if let error = model.fileError {
                Section { FormError(error) }
            }
            Section {
                List(model.rows, selection: $selected) { row in
                    HStack {
                        Toggle(row.name, isOn: Binding(get: { row.enabled }, set: { on in Task { await model.setEnabled(row.name, on) } }))
                            .labelsHidden().toggleStyle(.switch).controlSize(.mini).disabled(row.isError)
                        Text(row.name)
                        if row.isExternal { Text(L("extern")).foregroundStyle(.secondary) }
                        if let origin = row.origin {
                            Image(systemName: "shippingbox").foregroundStyle(.secondary).help(origin.label)
                                .accessibilityLabel(origin.label)
                        }
                        if let approval = row.approval { WaitingBadge(approval, compact: true, review: model.onReview) }
                        Spacer()
                        if row.isError {
                            Label(row.statusText, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).lineLimit(1).truncationMode(.tail)
                        } else {
                            Text(row.statusText).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                        }
                        if let n = row.toolCount { Text(L("%lld Tools", n)).foregroundStyle(.secondary).monospacedDigit() }
                    }
                    .tag(row.name)
                }
                .contextMenu(forSelectionType: String.self) { _ in } primaryAction: { names in
                    if let name = names.first { edit(name) }
                }
                .frame(height: 180)
                .accessibilityLabel(L("Server"))
                ListEditBar(addLabel: L("Server hinzufügen"), removeLabel: L("Server löschen"), canRemove: selected != nil,
                            add: { editing = Editing(draft: .init(name: "", isHTTP: false, commandLine: "", url: "", pairs: []), replacing: nil) },
                            remove: { confirmDelete = true }) {
                    Button(L("Bearbeiten …")) { if let selected { edit(selected) } }
                        .disabled(selected.flatMap(model.draft(for:)) == nil)
                }
            } header: {
                Text(L("Server"))
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(MCPSettingsViewModel.activeText(model.activeToolCount)).monospacedDigit()
                    if model.activeToolCount >= MCPSettingsViewModel.manyTools {
                        Text(MCPSettingsViewModel.manyToolsHint + " " + L("Unter „Bearbeiten …“ lassen sich je Server nur die nötigen erlauben."))
                    }
                }
                .foregroundStyle(.secondary)
            }
            secretsSection
        }
        .formStyle(.grouped)
        .task(id: active) { if active { await model.reload() } }
        .task(id: poll) { if poll.active, poll.connecting { await model.pollWhileConnecting() } }
        .sheet(item: $editing) { item in MCPEditor(model: model, item: item) { editing = nil } }
        .sheet(isPresented: $addingSecret) { SecretEditor(model: model) { addingSecret = false } }
        .onChange(of: addingSecret) { if addingSecret { model.clearSecretError() } }
        .confirmationDialog(L("„%@“ löschen?", selected ?? ""), isPresented: $confirmDelete) {
            Button(L("Löschen"), role: .destructive) { if let name = selected { selected = nil; Task { await model.delete(name) } } }
            Button(L("Abbrechen"), role: .cancel) {}
        }
    }

    private func edit(_ name: String) {
        guard let draft = model.draft(for: name) else { return }
        Task { editing = Editing(draft: draft, replacing: name, tools: await model.tools(of: name).map(\.name)) }
    }

    private var secretsSection: some View {
        Section {
            List(model.secretNames, id: \.self, selection: $selectedSecret) { name in
                Text(name).monospaced().tag(name)
            }
            .overlay {
                if model.secretNames.isEmpty { Text(L("Keine Secrets")).foregroundStyle(.secondary) }
            }
            .frame(height: 90)
            .accessibilityLabel(L("Secrets"))
            ListEditBar(addLabel: L("Secret hinzufügen"), removeLabel: L("Secret löschen"), canRemove: selectedSecret != nil,
                        add: { addingSecret = true },
                        remove: { if let n = selectedSecret { selectedSecret = nil; Task { await model.deleteSecret(n) } } })
        } header: {
            Text(L("Secrets"))
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let error = model.secretError { FormError(error) }
            }
        }
    }
}

/// Blatt „Secret hinzufügen“: Name und Wert, der Wert verdeckt.
struct SecretEditor: View {
    let model: MCPSettingsViewModel
    let close: () -> Void
    @State private var name = ""
    @State private var value = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Secret hinzufügen")).font(.headline)
            Form {
                TextField(L("Name"), text: $name)
                SecureField(L("Wert"), text: $value)
            }
            if let error = model.secretError { FormError(error) }
            HStack {
                Spacer()
                Button(L("Abbrechen"), role: .cancel, action: close).keyboardShortcut(.cancelAction)
                Button(L("Sichern")) {
                    // Offen lassen, bis es gespeichert ist: bei ungültigem Namen bleibt die Eingabe zum Korrigieren.
                    Task { if await model.setSecret(name, value: value) { close() } }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.isEmpty || value.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

struct MCPEditor: View {
    let model: MCPSettingsViewModel
    let item: MCPTab.Editing
    let close: () -> Void
    @State private var draft: MCPServerDraft
    @State private var error: String?
    @State private var testResult: String?
    @State private var testing = false
    @State private var testGeneration = 0
    @State private var search = ""

    init(model: MCPSettingsViewModel, item: MCPTab.Editing, close: @escaping () -> Void, search: String = "") {
        self.model = model; self.item = item; self.close = close
        _draft = State(initialValue: item.draft)
        _search = State(initialValue: search)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField(L("Name"), text: $draft.name)
                    Picker(L("Art"), selection: $draft.isHTTP) {
                        Text(L("Befehl (stdio)")).tag(false)
                        Text(L("URL (HTTP)")).tag(true)
                    }
                    .pickerStyle(.segmented)
                    if draft.isHTTP { TextField(L("URL"), text: $draft.url) } else { TextField(L("Befehl"), text: $draft.commandLine) }
                    Toggle(isOn: $draft.prefix) {
                        Text(L("Servername vor Werkzeugnamen"))
                        Text(L("Aus bei Gateways, deren Werkzeuge schon so heißen (z. B. „dienst_suche“)."))
                    }
                    LabeledContent {
                        HStack {
                            if testing { ProgressView().controlSize(.small) }
                            Button(L("Testen")) {
                                testGeneration += 1
                                let generation = testGeneration
                                testing = true; testResult = nil
                                Task {
                                    let result = await model.test(draft)
                                    guard generation == testGeneration else { return } // Entwurf hat sich geändert
                                    testResult = result; testing = false
                                }
                            }
                            .disabled(testing)
                        }
                    } label: {
                        Text(L("Verbindung"))
                        if let testResult { Text(testResult).lineLimit(2).foregroundStyle(testResult.contains(" ms") ? Color.secondary : Color.red) }
                    }
                }
                Section {
                    ForEach($draft.pairs) { $pair in
                        HStack {
                            TextField(L("Name"), text: $pair.key).labelsHidden()
                            TextField(L("Wert"), text: $pair.value).labelsHidden()
                            Button { draft.pairs.removeAll { $0.id == pair.id } } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(L("Zeile entfernen"))
                        }
                    }
                    Button { draft.pairs.append(.init(key: "", value: "")) } label: { Label(L("Zeile"), systemImage: "plus") }
                        .buttonStyle(.borderless)
                } header: {
                    Text(draft.isHTTP ? L("Header") : L("Env"))
                } footer: {
                    Text(L("Secrets als ${NAME} eintragen")).foregroundStyle(.secondary)
                }
                if !item.tools.isEmpty { toolsSection }
            }
            .formStyle(.grouped)
            if let error { FormError(error).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20) }
            HStack {
                Spacer()
                Button(L("Abbrechen"), role: .cancel, action: close).keyboardShortcut(.cancelAction)
                Button(L("Sichern")) {
                    Task { if let message = await model.save(draft, replacing: item.replacing) { error = message } else { close() } }
                }.keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 520, height: item.tools.isEmpty ? 480 : 640)
        .onChange(of: draft) { testGeneration += 1; testResult = nil; testing = false } // alter Testlauf gilt nicht mehr
    }

    /// Werkzeuge, auf die die Suche passt (Teil des Namens, ohne Groß/Klein), in der Reihenfolge des Servers.
    private var filtered: [String] {
        let q = search.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? item.tools : item.tools.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    /// Werkzeugliste mit Suche, Erlaubnisliste und Zähler (Toolkit-Design, „MCP“).
    private var toolsSection: some View {
        Section {
            Picker(L("Erlaubt"), selection: Binding(get: { draft.allowList != nil },
                                                 set: { draft.setUsesAllowList($0, tools: item.tools) })) {
                Text(L("Alle außer abgeschalteten")).tag(false)
                Text(L("Nur ausgewählte")).tag(true)
            }
            let active = draft.activeCount(item.tools)
            LabeledContent {
                Text(L("%lld von %lld", active, item.tools.count)).monospacedDigit()
            } label: {
                Text(L("Aktiv"))
                if active >= MCPSettingsViewModel.manyTools {
                    Text(MCPSettingsViewModel.manyToolsHint
                         + (draft.allowList == nil ? " " + L("Tipp: „Nur ausgewählte“ und nur die nötigen anhaken.") : ""))
                }
            }
            HStack {
                TextField(L("Suchen"), text: $search, prompt: Text(L("Name oder Präfix")))
                Button(L("Alle an")) { for t in filtered { draft.setToolEnabled(t, true) } }
                Button(L("Alle aus")) { for t in filtered { draft.setToolEnabled(t, false) } }
            }
            .accessibilityElement(children: .contain)
            ForEach(filtered, id: \.self) { tool in
                LabeledContent {
                    HStack(spacing: 16) {
                        Toggle(L("aktiv"), isOn: Binding(get: { draft.isToolEnabled(tool) }, set: { draft.setToolEnabled(tool, $0) }))
                        Toggle(L("ohne Rückfrage"), isOn: Binding(get: { draft.isAutoApproved(tool) }, set: { draft.setAutoApprove(tool, $0) }))
                    }
                    .toggleStyle(.checkbox)
                } label: {
                    Text(tool).lineLimit(1).monospaced()
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(tool)
            }
            if filtered.isEmpty { Text(L("Kein Werkzeug passt.")).foregroundStyle(.secondary) }
        } header: {
            Text(L("Werkzeuge"))
        } footer: {
            Text(L("„Alle an“ und „Alle aus“ gelten für die Werkzeuge, auf die die Suche passt.")).foregroundStyle(.secondary)
        }
    }
}
