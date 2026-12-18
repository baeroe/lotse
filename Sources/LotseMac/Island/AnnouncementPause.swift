import LotseCore

/// Ankündigung einer Aktion ohne Rückfrage (Design 5.7: App oder Adresse öffnen, MCP-Werkzeug, Merken auf „Ohne Rückfragen“):
/// eine Pause von `announceMs`; den Text zeigt die Insel als Status. Esc bricht den Zug ab und damit die Pause
/// (`CancellationError`), bevor etwas geschieht.
@MainActor
public final class AnnouncementPause: ActionAnnouncing {
    private let announceMs: () -> Int

    public init(announceMs: @escaping () -> Int) {
        self.announceMs = announceMs
    }

    public func announce(_ action: ActionDescription) async throws {
        try await Task.sleep(for: .milliseconds(announceMs()))
    }
}
