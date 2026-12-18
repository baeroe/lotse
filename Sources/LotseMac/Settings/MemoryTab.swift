import LotseCore
import SwiftUI

/// Reiter „Gedächtnis“: was Lotse sich gemerkt hat (ältester zuerst), bearbeiten, löschen, hinzufügen. Gilt sofort.
public struct MemoryTab: View {
    let model: MemoryViewModel
    /// Nach Stelle (die Datei kann doppelte Einträge haben).
    @State private var selected: Int?
    @State private var editing: Editing?

    /// Was das Blatt bearbeitet: einen neuen Eintrag oder den Eintrag mit diesem Text.
    enum Editing: Identifiable {
        case new
        case entry(String)
        var id: String { if case .entry(let text) = self { "entry:" + text } else { "new" } }
    }

    public init(model: MemoryViewModel) { self.model = model }

    /// Gleiches Blatt wie im Fenster, z. B. für `--render-shots`.
    public static func editor(model: MemoryViewModel, entry: String?) -> some View {
        MemoryEditor(model: model, editing: entry.map(Editing.entry) ?? .new, close: {})
    }

    public var body: some View {
        Form {
            Section {
                List(selection: $selected) {
                    ForEach(Array(model.entries.enumerated()), id: \.offset) { index, entry in
                        Text(entry).lineLimit(3).tag(index)
                    }
                }
                .contextMenu(forSelectionType: Int.self) { _ in } primaryAction: { rows in
                    if let index = rows.first { edit(index) }
                }
                .overlay {
                    if model.entries.isEmpty { Text(L("Noch nichts gemerkt.")).foregroundStyle(.secondary) }
                }
                .frame(height: 230)
                .accessibilityLabel(L("Einträge"))
                ListEditBar(addLabel: L("Eintrag hinzufügen"), removeLabel: L("Eintrag löschen"), canRemove: selected != nil,
                            add: { editing = .new }, remove: delete) {
                    Button(L("Bearbeiten …")) { if let selected { edit(selected) } }.disabled(selected == nil)
                }
            } header: {
                Text(L("Einträge"))
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("Lotse merkt sich etwas nur, wenn du zustimmst oder in „Auto“ der Prüfer es erlaubt; nach fremden Inhalten fragt Lotse immer.")).foregroundStyle(.secondary)
                    if let hint = model.hint {
                        Label(hint, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.secondary)
                    }
                    if let problem = model.fileProblem { FormError(problem) }
                    if let error = model.saveError { FormError(error) }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { Task { await model.reload() } }
        .onChange(of: model.entries) { if let selected, !model.entries.indices.contains(selected) { self.selected = nil } }
        .sheet(item: $editing) { item in MemoryEditor(model: model, editing: item) { editing = nil } }
    }

    private func edit(_ index: Int) {
        guard model.entries.indices.contains(index) else { return }
        editing = .entry(model.entries[index])
    }

    private func delete() {
        guard let index = selected else { return }
        selected = nil
        Task { await model.delete(at: index) }
    }
}

/// Blatt zum Hinzufügen oder Bearbeiten. Der Text liegt als Entwurf im Modell, damit er beim Schließen des Fensters gespeichert wird.
struct MemoryEditor: View {
    let model: MemoryViewModel
    let editing: MemoryTab.Editing
    let close: () -> Void

    private var text: Binding<String> {
        switch editing {
        case .new: Binding(get: { model.newEntry }, set: { model.newEntry = $0 })
        case .entry(let entry): Binding(get: { model.draft(for: entry) }, set: { model.setDraft($0, for: entry) })
        }
    }

    private var isNew: Bool { if case .new = editing { true } else { false } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? L("Neuer Eintrag") : L("Eintrag bearbeiten")).font(.headline)
            TextField(L("Eintrag"), text: text, axis: .vertical)
                .labelsHidden()
                .lineLimit(3...6)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button(L("Abbrechen"), role: .cancel) {
                    switch editing {
                    case .new: model.newEntry = ""
                    case .entry(let entry): model.setDraft(entry, for: entry)
                    }
                    close()
                }
                .keyboardShortcut(.cancelAction)
                Button(isNew ? L("Hinzufügen") : L("Sichern")) {
                    Task {
                        switch editing {
                        case .new: await model.addNewEntry()
                        case .entry(let entry): await model.commitDraft(for: entry)
                        }
                        close()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isNew && MemoryStore.sanitize(model.newEntry).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
