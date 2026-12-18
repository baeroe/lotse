import SwiftUI

/// Fehler in der Fußzeile einer Section: Warnsymbol und Text in Systemrot (nicht nur Farbe).
struct FormError: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// „+“ und „−“ unter einer Liste wie in den Systemeinstellungen, rechts davon optional weitere Knöpfe.
struct ListEditBar<Trailing: View>: View {
    let addLabel: String
    let removeLabel: String
    let canRemove: Bool
    let add: () -> Void
    let remove: () -> Void
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 0) {
            Button(action: add) { Image(systemName: "plus").frame(width: 22, height: 18) }
                .help(addLabel)
                .accessibilityLabel(addLabel)
            Divider().frame(height: 14)
            Button(action: remove) { Image(systemName: "minus").frame(width: 22, height: 18) }
                .help(removeLabel)
                .accessibilityLabel(removeLabel)
                .disabled(!canRemove)
            Spacer()
            trailing()
        }
        .buttonStyle(.borderless)
    }
}

extension ListEditBar where Trailing == EmptyView {
    init(addLabel: String, removeLabel: String, canRemove: Bool, add: @escaping () -> Void, remove: @escaping () -> Void) {
        self.init(addLabel: addLabel, removeLabel: removeLabel, canRemove: canRemove, add: add, remove: remove) { EmptyView() }
    }
}
