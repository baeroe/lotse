import Foundation
import LotseCore

extension Modes {
    /// `session` als erstes Argument: Befehl der alten Sitzungs-Hooks, tut nichts mehr (`SessionCommand`), Exit 0.
    static func isSessionCommand(_ arguments: [String]) -> Bool { arguments.dropFirst().first == "session" }

    static func runSessionCommand(_ arguments: [String]) -> Never {
        let out = SessionCommand.run(Array(arguments.dropFirst(2)))
        FileHandle.standardError.write(Data(out.stderr.utf8))
        exit(out.code)
    }

    /// `hook` als erstes Argument: ein Hook-Ereignis von Claude Code (`ClaudeHookCommand`), ohne Oberfläche. stdout nur die
    /// Antwort an Claude Code; immer Exit 0.
    static func isHookCommand(_ arguments: [String]) -> Bool { arguments.dropFirst().first == "hook" }

    static func runHookCommand(_ arguments: [String]) -> Never {
        L10n.language = .en
        let path = NoticeSocketServer.path(in: LotseHome.current)
        let out = ClaudeHookCommand.run(Array(arguments.dropFirst(2)),
                                        stdin: { FileHandle.standardInput.readData(upToCount: ClaudeHookEvent.maxHookInput + 1) },
                                        environment: ProcessInfo.processInfo.environment, ppid: getppid(), tty: ProcessScan.tty(of:)) { line, timeout in
            NoticeSocketClient.request(line, path: path, timeout: timeout)
        }
        FileHandle.standardOutput.write(Data(out.stdout.utf8))
        FileHandle.standardError.write(Data(out.stderr.utf8))
        exit(0)
    }
}

extension Modes {
    /// `hooks` als erstes Argument: Hooks für Claude Code einrichten/entfernen/prüfen (`HooksCommand`), ohne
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
