import Foundation

/// `Lotse session …`: Befehl der alten Sitzungs-Hooks (bis 2026-12-18). Tut nichts mehr, Exit 0 mit einem Hinweis auf stderr,
/// damit alte Hooks nie eine zweite Lotse starten oder Claude Code aufhalten. Neue Hooks rufen `Lotse hook claude` auf
/// (`Lotse hooks install claude` ersetzt die alten Einträge).
public enum SessionCommand {
    public static let hint = "Lotse session is no longer used. Run: Lotse hooks install claude\n"

    public static func run(_ args: [String]) -> NotifyCommand.Output { NotifyCommand.Output(stderr: hint) }
}
