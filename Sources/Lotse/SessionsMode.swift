import Foundation
import LotseCore

extension Modes {
    /// `session` als erstes Argument: Zustand einer Agenten-Sitzung an den laufenden Lotse (`SessionCommand`), ohne Oberfläche,
    /// Ausgabe englisch, nie auf stdout (Hooks).
    static func isSessionCommand(_ arguments: [String]) -> Bool { arguments.dropFirst().first == "session" }

    static func runSessionCommand(_ arguments: [String]) -> Never {
        L10n.language = .en
        let path = NoticeSocketServer.path(in: LotseHome.current)
        let out = SessionCommand.run(Array(arguments.dropFirst(2)),
                                     stdin: { FileHandle.standardInput.readData(upToCount: SessionCommand.maxHookInput + 1) },
                                     environment: ProcessInfo.processInfo.environment) { NoticeSocketClient.send($0, to: path) }
        FileHandle.standardOutput.write(Data(out.stdout.utf8))
        FileHandle.standardError.write(Data(out.stderr.utf8))
        exit(out.code)
    }
}

extension Modes {
    /// `hooks` als erstes Argument: Hooks für Claude Code, Codex und pi einrichten/entfernen/prüfen (`HooksCommand`), ohne
    /// Oberfläche, Ausgabe englisch. Die Hooks rufen genau dieses Binary auf.
    static func isHooksCommand(_ arguments: [String]) -> Bool { arguments.dropFirst().first == "hooks" }

    static func runHooksCommand(_ arguments: [String]) -> Never {
        L10n.language = .en
        let out = HooksCommand.run(Array(arguments.dropFirst(2)), installer: hookInstaller())
        FileHandle.standardOutput.write(Data(out.stdout.utf8))
        FileHandle.standardError.write(Data(out.stderr.utf8))
        exit(out.code)
    }

    /// Home des Nutzers (`HOME`, sonst das des Kontos; `AgentDetection.userHome`), Sicherungen in `~/.lotse/backups/hooks`, Hooks rufen dieses Binary.
    static func hookInstaller() -> HookInstaller {
        HookInstaller(home: AgentDetection.userHome(), backups: HookInstaller.backups(in: LotseHome.current),
                      lotse: Bundle.main.executablePath ?? CommandLine.arguments[0])
    }
}

private extension FileHandle {
    func readData(upToCount n: Int) -> Data { (try? read(upToCount: n)) ?? nil ?? Data() }
}
