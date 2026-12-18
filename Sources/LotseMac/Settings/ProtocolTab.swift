import AppKit
import LotseCore
import SwiftUI

/// Reiter „Protokoll“: was gesagt und getan wurde (aus dem Messprotokoll), heute live. Nur lesen.
public struct ProtocolTab: View {
    let model: ProtocolViewModel
    let general: SettingsViewModel
    /// Nur solange das Fenster offen ist, wird nachgesehen.
    let active: Bool

    public init(model: ProtocolViewModel, general: SettingsViewModel, active: Bool = true) {
        self.model = model
        self.general = general
        self.active = active
    }

    private var day: Binding<String> {
        Binding(get: { model.selectedDay }, set: { day in Task { await model.select(day) } })
    }

    private var traceOn: Binding<Bool> {
        Binding(get: { general.settings.trace }, set: { on in Task { await general.update { $0.trace = on } } })
    }

    public var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    LabeledContent(L("Tag")) {
                        HStack {
                            Picker(L("Tag"), selection: day) {
                                ForEach(model.days, id: \.self) { Text(model.label(for: $0)).tag($0) }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .fixedSize()
                            Button(L("Im Finder zeigen"), action: reveal)
                                .disabled(!model.canReveal)
                        }
                    }
                    Toggle(L("Protokoll schreiben"), isOn: traceOn)
                } footer: {
                    if !general.settings.trace || model.notice != nil {
                        VStack(alignment: .leading, spacing: 4) {
                            if !general.settings.trace {
                                Text(L("Protokoll ist aus: Lotse schreibt gerade nichts mit. Einschalten mit „Protokoll schreiben“ (in settings.json: „trace“)."))
                                    .foregroundStyle(.secondary)
                            }
                            if let notice = model.notice {
                                Label(notice, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            GroupBox {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(model.lines) { Row(line: $0) }
                    }
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                }
                .defaultScrollAnchor(.bottom)
                .defaultScrollAnchor(.bottom, for: .sizeChanges)
                .overlay {
                    if let empty = model.emptyText { Text(empty).foregroundStyle(.secondary) }
                }
            }
            .padding([.horizontal, .bottom], 20)
        }
        .task(id: active) { if active { await model.poll() } }
    }

    private func reveal() {
        if let file = model.fileURL {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        } else {
            NSWorkspace.shared.open(model.folderURL)
        }
    }

    private struct Row: View {
        let line: TraceLine

        var body: some View {
            switch line.style {
            case .turnStart:
                HStack(spacing: 8) {
                    VStack { Divider() }
                    Text(line.time).font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                    VStack { Divider() }
                }
                .padding(.top, 6)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L("Neuer Zug, %@", line.time))
            case .turnEnd:
                entry(icon: "flag.checkered", tint: .secondary) {
                    Text(line.text).font(.caption).foregroundStyle(.secondary)
                }
            case .user:
                entry(icon: "person.fill", tint: Color.accentColor) {
                    Text("\(Text(L("Du")).bold())  \(line.text)")
                }
            case .assistant:
                entry(icon: "bubble.left.fill", tint: .purple) {
                    Text("\(Text("Lotse").bold())  \(line.text)")
                }
            case .tool, .toolFailed:
                entry(icon: line.style == .tool ? "checkmark.circle" : "xmark.circle", tint: line.style == .tool ? .green : .red) {
                    Text(line.text).font(.callout.monospaced())
                }
            case .asked:
                entry(icon: "questionmark.bubble.fill", tint: .orange) { Text(line.text) }
            case .announced:
                entry(icon: "megaphone", tint: .secondary) { Text(line.text).foregroundStyle(.secondary) }
            case .receipt:
                entry(icon: "doc.text.magnifyingglass", tint: .secondary) { Text(line.text).font(.caption).foregroundStyle(.secondary) }
            }
        }

        /// Zeit | Symbol | Text, darunter klein die Einzelheiten.
        private func entry(icon: String, tint: some ShapeStyle, @ViewBuilder content: () -> some View) -> some View {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(line.time).font(.caption.monospacedDigit()).foregroundStyle(.tertiary).frame(width: 54, alignment: .leading)
                Image(systemName: icon).foregroundStyle(tint).frame(width: 16)
                VStack(alignment: .leading, spacing: 2) {
                    content().frame(maxWidth: .infinity, alignment: .leading)
                    if let detail = line.detail {
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}
