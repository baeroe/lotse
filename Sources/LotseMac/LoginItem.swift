import Foundation
import LotseCore
import Observation
import ServiceManagement

/// Start bei der Anmeldung, wie macOS ihn sieht. Steht nie in settings.json: der Nutzer kann das Anmeldeobjekt auch in den
/// Systemeinstellungen abschalten, die Wahrheit ist `SMAppService.status`.
public enum LoginItemState: Equatable, Sendable {
    case off, on
    /// Eingetragen, aber macOS wartet auf die Freigabe unter Systemeinstellungen › Allgemein › Anmeldeobjekte.
    case requiresApproval
}

/// Zugang zum Anmeldeobjekt; in Tests und Bildern eine Attrappe, nie das echte `SMAppService`.
public protocol LoginItemService {
    var state: LoginItemState { get }
    func register() throws
    func unregister() throws
    func openSystemSettings()
}

/// Das echte Anmeldeobjekt: die App selbst (`SMAppService.mainApp`).
public struct SystemLoginItem: LoginItemService {
    public init() {}

    public var state: LoginItemState {
        switch SMAppService.mainApp.status {
        case .enabled: .on
        case .requiresApproval: .requiresApproval
        default: .off // .notRegistered, .notFound
        }
    }

    public func register() throws { try SMAppService.mainApp.register() }
    public func unregister() throws { try SMAppService.mainApp.unregister() }
    public func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}

/// Fester Stand ohne macOS (Bilder, Fenster in Tests); Ein- und Ausschalten ändern nur den Stand.
public final class FixedLoginItem: LoginItemService {
    public var state: LoginItemState
    public init(_ state: LoginItemState = .off) { self.state = state }
    public func register() throws { state = .on }
    public func unregister() throws { state = .off }
    public func openSystemSettings() {}
}

/// Schalter „Bei der Anmeldung starten“ im Reiter Allgemein. Liest den Stand bei jedem Öffnen bzw. Zurückkommen neu.
@Observable public final class LoginItemModel {
    @ObservationIgnored private let service: any LoginItemService
    public private(set) var state: LoginItemState
    /// Warum Ein- oder Ausschalten scheiterte.
    public private(set) var error: String?

    public init(service: any LoginItemService) {
        self.service = service
        state = service.state
    }

    /// Ein, auch wenn macOS noch auf die Freigabe wartet (der Eintrag besteht).
    public var isOn: Bool { state != .off }

    public func refresh() { state = service.state }

    public func setEnabled(_ on: Bool) {
        error = nil
        do {
            if on { try service.register() } else { try service.unregister() }
        } catch {
            self.error = L("Anmeldeobjekt nicht geändert: %@", error.localizedDescription)
        }
        refresh()
    }

    public func openSystemSettings() { service.openSystemSettings() }
}
