import Foundation
import Testing
@testable import LotseCore

@Suite struct ProcessScanTests {
    @Test func recognizesInteractiveAgents() {
        #expect(ProcessScan.match(arguments: ["claude", "--dangerously-skip-permissions"]) == "claude")
        #expect(ProcessScan.match(arguments: ["claude", "--resume", "f065"]) == "claude")
        #expect(ProcessScan.match(arguments: ["/Users/x/.local/bin/claude"]) == "claude")
        #expect(ProcessScan.match(arguments: ["2.1.352"], executable: "/Users/x/.local/share/claude/versions/2.1.352") == "claude")
        #expect(ProcessScan.match(arguments: ["codex"]) == "codex")
        #expect(ProcessScan.match(arguments: ["node", "/opt/homebrew/lib/node_modules/@openai/codex/bin/codex.js"]) == "codex")
        #expect(ProcessScan.match(arguments: ["node", "/Users/x/Library/pnpm/bin/pi"]) == "pi")
        #expect(ProcessScan.match(arguments: ["pi", "--mode", "tui"]) == "pi")
    }

    @Test func ignoresHelpersAndHeadlessRuns() {
        #expect(ProcessScan.match(arguments: ["/Users/x/.local/bin/claude", "daemon", "run"]) == nil)
        #expect(ProcessScan.match(arguments: ["claude", "bg-pty-host", "--bg-pty-host", "/tmp/x.sock"]) == nil)
        #expect(ProcessScan.match(arguments: ["claude", "bg-spare", "--bg-spare", "/tmp/x"]) == nil)
        #expect(ProcessScan.match(arguments: ["claude", "-p", "hallo"]) == nil)
        #expect(ProcessScan.match(arguments: ["claude", "--model", "x", "--print", "hallo"]) == nil)
        #expect(ProcessScan.match(arguments: ["codex", "exec", "mach"]) == nil)
        #expect(ProcessScan.match(arguments: ["codex", "mcp-server"]) == nil)
        #expect(ProcessScan.match(arguments: ["pi", "--mode", "rpc"]) == nil)
        #expect(ProcessScan.match(arguments: ["node", "server.js"]) == nil)
        #expect(ProcessScan.match(arguments: ["zsh"]) == nil)
        #expect(ProcessScan.match(arguments: ["pipenv"]) == nil)
        #expect(ProcessScan.match(arguments: []) == nil)
    }

    @Test func parsesProcArgs() {
        var bytes: [UInt8] = [2, 0, 0, 0]
        bytes += Array("/usr/bin/claude".utf8) + [0, 0, 0]
        bytes += Array("claude".utf8) + [0] + Array("--resume".utf8) + [0] + Array("HOME=/x".utf8) + [0]
        let parsed = ProcessScan.parseProcArgs(bytes)
        #expect(parsed?.executable == "/usr/bin/claude")
        #expect(parsed?.argv == ["claude", "--resume"])
        #expect(ProcessScan.parseProcArgs([0, 0, 0, 0, 1]) == nil)
        #expect(ProcessScan.parseProcArgs([]) == nil)
    }

    /// Liest nur den eigenen Prozess (Argumente, Ordner, Eltern), nichts anderes.
    @Test func readsOwnProcess() throws {
        let pid = getpid()
        let args = try #require(ProcessScan.arguments(pid))
        #expect(!args.argv.isEmpty)
        #expect(ProcessScan.workingDirectory(pid) == FileManager.default.currentDirectoryPath)
        #expect(ProcessScan.isAlive(pid))
        #expect(!ProcessScan.isAlive(0))
        #expect(ProcessScan.ancestors(of: pid).first == getppid() || getppid() == 1)
        var info = try #require(ProcessScan.bsdInfo(pid))
        let comm = withUnsafeBytes(of: &info.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        #expect(ProcessScan.pids(named: comm).contains(pid))
        #expect(ProcessScan.pids(named: "gibt-es-nicht-xy").isEmpty)
    }

    @Test func feedFillsTheBook() {
        let book = SessionBook()
        let feed = ProcessFeed(book: book, scan: { [AgentProcess(pid: 5, ppid: 1, agent: "claude", folder: "/x/lotse")] }, alive: { _ in true })
        feed.once()
        #expect(book.sessions.map(\.id) == ["process:5"])
        #expect(book.sessions.first?.name == "lotse" && book.sessions.first?.state == .unknown)
    }
}
