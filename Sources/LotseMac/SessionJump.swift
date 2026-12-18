import AppKit
import LotseCore
import os

/// Klick auf eine Pill: zur Sitzung springen, die Terminal-App nach vorn holen, in der der Agent läuft: die erste normale App
/// in der Eltern-Kette seines Prozesses. Lotse sendet dafür keine Tasten und klickt nichts.
public enum SessionJump {
    nonisolated private static let log = Logger(subsystem: "dev.hauss.lotse", category: "sessions")

    public static func perform(_ session: AgentSession) {
        let pid = session.pid
        Task.detached {
            var candidates: [Int32] = []
            if let pid { candidates += [pid] + ProcessScan.ancestors(of: pid) }
            await MainActor.run { activate(candidates) }
        }
    }

    /// Die erste normale App unter den Kandidaten nach vorn (über `openApplication`: eine App ohne Fokus darf eine andere so
    /// aktivieren).
    @MainActor static func activate(_ candidates: [Int32]) {
        for pid in candidates {
            guard let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular, let url = app.bundleURL
            else { continue }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
                if let error { log.error("App nicht aktiviert: \(String(describing: error), privacy: .public)") }
            }
            return
        }
        log.info("Keine App zur Sitzung gefunden")
    }
}
