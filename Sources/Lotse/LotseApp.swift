import AppKit
import LotseCore
import LotseMac

@main
enum LotseApp {
    static func main() {
        // Als MCP-Server (`Lotse --mcp`, von anderen Harnesses gestartet): keine App, kein Fenster, kein Menüleisten-Symbol.
        if Modes.isMCPServer(CommandLine.arguments) { Modes.runMCPServer() }
        // `Lotse pack install|link|update|uninstall|list`: Paket-Befehle, ebenfalls ohne App.
        if Modes.isPackCommand(CommandLine.arguments) { Modes.runPackCommand(CommandLine.arguments) }
        // `Lotse notify --title …`: Meldung an den laufenden Lotse (Unix-Socket), ebenfalls ohne App.
        if Modes.isNotifyCommand(CommandLine.arguments) { Modes.runNotifyCommand(CommandLine.arguments) }
        // `Lotse session …`: Befehl alter Hooks, tut nichts mehr (nie eine zweite App starten).
        if Modes.isSessionCommand(CommandLine.arguments) { Modes.runSessionCommand(CommandLine.arguments) }
        // `Lotse hook claude --event …`: Hook-Ereignis von Claude Code an den laufenden Lotse, ohne App.
        if Modes.isHookCommand(CommandLine.arguments) { Modes.runHookCommand(CommandLine.arguments) }
        // `Lotse hooks install|uninstall|status claude`: Hooks für Claude Code, ebenfalls ohne App.
        if Modes.isHooksCommand(CommandLine.arguments) { Modes.runHooksCommand(CommandLine.arguments) }
        // `Lotse skills list|get`: die mitgelieferten Agent Skills für Coding-Agenten, ebenfalls ohne App.
        if Modes.isSkillsCommand(CommandLine.arguments) { Modes.runSkillsCommand(CommandLine.arguments) }
        // `Lotse --stt-bench <proben>`: Prüfstand der Spracherkennung (Apple gegen Endpunkt), ohne App und Mikrofon.
        if STTBenchMode.isCommand(CommandLine.arguments) { STTBenchMode.run(CommandLine.arguments) }
        // Sprache der Oberfläche vor dem ersten Text (Menü, Insel, Fenster); ein Wechsel im Reiter gilt nach dem Neustart.
        L10n.language = Modes.uiLanguage(arguments: CommandLine.arguments) ?? SettingsStore.language(at: LotseHome.current.settingsFile)
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.mainMenu = AppMenu.make() // unsichtbar; reicht ⌘C/⌘V/⌘W an Felder und Fenster
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let controller = AppController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller.start(arguments: CommandLine.arguments)
    }

    /// Erst die MCP-Server beenden (sonst laufen sie in eigener Prozessgruppe weiter), dann die App.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        controller.stop()
        Task {
            await controller.shutdownMCP()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

/// Beenden aus einem Runloop-Block statt aus einem Swift-Task oder einem Dispatch-Block: `terminate` dreht dort eine verschachtelte Schleife,
/// die die Hauptwarteschlange nicht leert, solange der aufrufende Block läuft; `applicationShouldTerminate` wartet aber auf einen Task darin.
func terminateFromRunLoop() {
    RunLoop.main.perform { NSApp.terminate(nil) }
}
