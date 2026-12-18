import Foundation
import LotseCore
import Testing
@testable import LotseMac

/// Start bei der Anmeldung: der Stand kommt nur von der Attrappe (nie vom echten `SMAppService`), nichts aus settings.json.
@Suite struct LoginItemTests {
    final class FakeLoginItem: LoginItemService {
        var state: LoginItemState
        /// Was `register()` hinterlässt (macOS kann auf die Freigabe warten).
        var afterRegister = LoginItemState.on
        var failure: (any Error)?
        var calls: [String] = []
        init(_ state: LoginItemState = .off) { self.state = state }
        func register() throws {
            calls.append("register")
            if let failure { throw failure }
            state = afterRegister
        }
        func unregister() throws {
            calls.append("unregister")
            if let failure { throw failure }
            state = .off
        }
        func openSystemSettings() { calls.append("open") }
    }

    @Test func switchesOnAndOff() {
        let service = FakeLoginItem()
        let model = LoginItemModel(service: service)
        #expect(!model.isOn)
        model.setEnabled(true)
        #expect(model.state == .on && model.isOn)
        model.setEnabled(false)
        #expect(model.state == .off && !model.isOn)
        #expect(service.calls == ["register", "unregister"])
        #expect(model.error == nil)
    }

    /// Eingetragen, aber macOS wartet: Schalter bleibt an, der Reiter zeigt den Hinweis mit Knopf.
    @Test func waitingForApprovalCountsAsOn() {
        let service = FakeLoginItem()
        service.afterRegister = .requiresApproval
        let model = LoginItemModel(service: service)
        model.setEnabled(true)
        #expect(model.state == .requiresApproval && model.isOn)
        model.openSystemSettings()
        #expect(service.calls == ["register", "open"])
    }

    /// In den Systemeinstellungen abgeschaltet: der nächste Blick (Reiter öffnen, App aktiv) zeigt es.
    @Test func refreshReadsTheSystemState() {
        let service = FakeLoginItem(.on)
        let model = LoginItemModel(service: service)
        #expect(model.isOn)
        service.state = .off
        #expect(model.isOn)
        model.refresh()
        #expect(!model.isOn)
    }

    @Test func failureShowsAnErrorAndKeepsTheRealState() {
        let service = FakeLoginItem()
        service.failure = CocoaError(.fileWriteNoPermission)
        let model = LoginItemModel(service: service)
        model.setEnabled(true)
        #expect(model.state == .off)
        #expect(model.error?.hasPrefix(L("Anmeldeobjekt nicht geändert: %@", "")) == true)
        service.failure = nil
        model.setEnabled(true)
        #expect(model.error == nil && model.state == .on)
    }
}
