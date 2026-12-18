import Combine
import AppKit
import SwiftUI
import LotseCore

public struct PermissionsView: View {
    @State private var statuses: [Permission: PermissionStatus] = [:]
    /// Feste Stände statt der echten, z. B. für `--render-shots`.
    private let fixed: [Permission: PermissionStatus]?
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    public init() { fixed = nil }
    public init(sample: [Permission: PermissionStatus]) { fixed = sample; _statuses = State(initialValue: sample) }

    public var body: some View {
        Form {
            Section {
                ForEach(Permission.allCases, id: \.self) { p in
                    let status = statuses[p] ?? Permissions.status(p)
                    LabeledContent {
                        Button(L("Öffnen …")) {
                            Task {
                                if Permissions.status(p) != .granted { await Permissions.request(p) }
                                NSWorkspace.shared.open(Permissions.settingsURL(p))
                            }
                        }
                        .accessibilityLabel(L("%@ in den Systemeinstellungen öffnen", Permissions.title(p)))
                    } label: {
                        Label {
                            Text(Permissions.title(p))
                        } icon: {
                            Image(systemName: Self.symbol(status)).foregroundStyle(Self.color(status))
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Permissions.title(p))
                        .accessibilityValue(Self.statusText(status))
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .onAppear(perform: refresh)
        .onReceive(timer) { _ in refresh() }
    }

    private func refresh() {
        guard fixed == nil else { return }
        statuses = Dictionary(uniqueKeysWithValues: Permission.allCases.map { ($0, Permissions.status($0)) })
    }

    static func symbol(_ s: PermissionStatus) -> String {
        switch s {
        case .granted: "checkmark.circle.fill"
        case .denied: "xmark.circle.fill"
        case .notDetermined: "questionmark.circle.fill"
        }
    }

    static func color(_ s: PermissionStatus) -> Color {
        switch s {
        case .granted: .green
        case .denied: .red
        case .notDetermined: .orange
        }
    }

    /// Für VoiceOver: der Stand in Worten, nicht nur als Farbe.
    static func statusText(_ s: PermissionStatus) -> String {
        switch s {
        case .granted: L("erteilt")
        case .denied: L("fehlt")
        case .notDetermined: L("noch nicht gefragt")
        }
    }
}
