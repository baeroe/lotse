import Combine
import AppKit
import SwiftUI
import LotseCore

public struct PermissionsView: View {
    @State private var statuses: [Permission: PermissionStatus] = [:]
    /// Feste Stände statt der echten, z. B. für `--render-shots`.
    private let fixed: [Permission: PermissionStatus]?
    private let fixedTerminals: [AutomationRow.Terminal]?
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    public init() { fixed = nil; fixedTerminals = nil }
    public init(sample: [Permission: PermissionStatus], terminals: [AutomationRow.Terminal] = []) {
        fixed = sample
        fixedTerminals = terminals
        _statuses = State(initialValue: sample)
    }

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
            let terminals = fixedTerminals ?? AutomationRow.installed()
            if !terminals.isEmpty {
                Section {
                    ForEach(terminals, id: \.bundleID) { AutomationRow(terminal: $0, fixed: fixedTerminals != nil) }
                } header: {
                    Text(L("Terminal steuern"))
                } footer: {
                    Text(L("Für den Sprung zu einer Claude-Code-Sitzung: Lotse holt Fenster, Tab und Split nach vorn, tippt aber nie etwas ein."))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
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

/// Eine Zeile „Lotse darf <Terminal> steuern“ (Automation-Recht für den Sprung, Design-Nachtrag Leitstelle).
public struct AutomationRow: View {
    public struct Terminal: Equatable, Sendable {
        public var bundleID: String
        public var name: String
        /// Fester Stand (Bilder).
        public var status: Automation.Status?
        public init(bundleID: String, name: String, status: Automation.Status? = nil) { self.bundleID = bundleID; self.name = name; self.status = status }
    }

    let terminal: Terminal
    let fixed: Bool
    @State private var status: Automation.Status = .unknown

    public init(terminal: Terminal, fixed: Bool = false) { self.terminal = terminal; self.fixed = fixed }

    public static func installed() -> [Terminal] { Automation.installedTerminals().map { Terminal(bundleID: $0.bundleID, name: $0.name) } }

    public var body: some View {
        LabeledContent {
            switch status {
            case .granted:
                EmptyView()
            case .notDetermined, .unknown:
                Button(L("Erlauben")) { ask() }
            case .notRunning:
                Text(L("Läuft nicht, erst starten")).foregroundStyle(.secondary)
            case .denied:
                Button(L("Öffnen …")) { NSWorkspace.shared.open(Automation.settingsURL) }
            }
        } label: {
            Label {
                Text(L("%@ steuern", terminal.name))
            } icon: {
                Image(systemName: Self.symbol(status)).foregroundStyle(Self.color(status))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L("%@ steuern", terminal.name))
            .accessibilityValue(Self.text(status))
        }
        .onAppear(perform: refresh)
    }

    private func refresh() {
        if let s = terminal.status { status = s; return }
        guard !fixed else { return }
        let id = terminal.bundleID
        Task { status = await Task.detached { Automation.status(bundleID: id) }.value }
    }

    private func ask() {
        let id = terminal.bundleID
        Task { status = await Automation.request(bundleID: id) }
    }

    static func symbol(_ s: Automation.Status) -> String {
        switch s {
        case .granted: "checkmark.circle.fill"
        case .denied: "xmark.circle.fill"
        case .notDetermined, .notRunning, .unknown: "questionmark.circle.fill"
        }
    }

    static func color(_ s: Automation.Status) -> Color {
        switch s {
        case .granted: .green
        case .denied: .red
        case .notDetermined, .notRunning, .unknown: .orange
        }
    }

    static func text(_ s: Automation.Status) -> String {
        switch s {
        case .granted: L("erteilt")
        case .denied: L("fehlt")
        case .notDetermined, .unknown: L("noch nicht gefragt")
        case .notRunning: L("Läuft nicht, erst starten")
        }
    }
}
