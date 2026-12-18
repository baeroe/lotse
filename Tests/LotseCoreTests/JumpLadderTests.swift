import Foundation
import Testing
@testable import LotseCore

/// Sprung-Leiter mit Attrappe: keine echten Prozesse, Apps oder Skripte.
@Suite struct JumpLadderTests {
    final class Fake: JumpActions, @unchecked Sendable {
        private let lock = NSLock()
        var parents: [Int32: Int32] = [:]
        var ttys: [Int32: String] = [:]
        var apps: [Int32: String] = [:]
        var focusable: Set<String> = []
        var titles: [String] = []
        var tmux: (tty: String?, pid: Int32?)?
        private(set) var calls: [String] = []
        func log(_ s: String) { lock.withLock { calls.append(s) } }

        func tmuxSelect(socket: String, pane: String) async -> (tty: String?, pid: Int32?)? { log("tmux \(socket) \(pane)"); return tmux }
        func ancestors(of pid: Int32) -> [Int32] {
            var out: [Int32] = [], cur = pid
            while let p = parents[cur] { out.append(p); cur = p }
            return out
        }
        func tty(of pid: Int32) -> String? { ttys[pid] }
        func app(pid: Int32) async -> HostApp? { apps[pid].map { HostApp(pid: pid, bundleID: $0) } }
        func app(bundleID: String) async -> HostApp? { apps.first { $0.value == bundleID }.map { HostApp(pid: $0.key, bundleID: $0.value) } }
        func focus(_ host: HostApp, tty: String) async -> Bool { log("focus \(host.bundleID) \(tty)"); return focusable.contains(tty) }
        func raise(_ host: HostApp, titleContains: String) async -> Bool { log("raise \(titleContains)"); return titles.contains { $0.contains(titleContains) } }
        func activate(_ host: HostApp) async -> Bool { log("activate \(host.bundleID)"); return true }
    }

    /// Claude direkt in Ghostty: das tty von claude ist das des Terminals.
    @Test func ghosttyByTTY() async {
        let f = Fake()
        f.parents = [500: 400, 400: 300]
        f.apps = [300: "com.mitchellh.ghostty"]
        f.focusable = ["/dev/ttys004"]
        let out = await JumpLadder.run(SessionLocation(pid: 500, tty: "/dev/ttys004"), folderName: "shop", actions: f)
        #expect(out.steps == [.terminal] && out.host == HostApp(pid: 300, bundleID: "com.mitchellh.ghostty"))
        #expect(f.calls == ["focus com.mitchellh.ghostty /dev/ttys004", "activate com.mitchellh.ghostty"])
    }

    /// Multiplexer ohne Adapter (etwa herdr): claude hat das tty des Multiplexers, das Terminal kennt das des Clients weiter oben.
    @Test func multiplexerClientUpTheChain() async {
        let f = Fake()
        f.parents = [500: 450, 450: 420, 420: 300]  // claude → Server → Client → Ghostty
        f.ttys = [450: "/dev/ttys032", 420: "/dev/ttys000"]
        f.apps = [300: "com.mitchellh.ghostty"]
        f.focusable = ["/dev/ttys000"]
        let out = await JumpLadder.run(SessionLocation(pid: 500, tty: "/dev/ttys032"), folderName: nil, actions: f)
        #expect(out.steps == [.terminal])
        #expect(f.calls.filter { $0.hasPrefix("focus") } == ["focus com.mitchellh.ghostty /dev/ttys032", "focus com.mitchellh.ghostty /dev/ttys000"])
    }

    /// tmux: Pane wählen, dann das tty des Clients im Terminal fokussieren (der tmux-Server hängt nicht unter dem Terminal).
    @Test func tmuxThenTerminal() async {
        let f = Fake()
        f.parents = [700: 650, 650: 300]
        f.apps = [300: "com.apple.Terminal"]
        f.tmux = ("/dev/ttys009", 700)
        f.focusable = ["/dev/ttys009"]
        let loc = SessionLocation(pid: 500, tty: "/dev/ttys012", tmuxSocket: "/private/tmp/tmux-501/default", tmuxPane: "%3")
        let out = await JumpLadder.run(loc, folderName: "shop", actions: f)
        #expect(out.steps == [.tmux, .terminal] && out.host?.bundleID == "com.apple.Terminal")
        #expect(f.calls.first == "tmux /private/tmp/tmux-501/default %3")
    }

    /// Unbekanntes Terminal: Fenster nach Ordnernamen heben, dann App aktivieren; ohne App in der Kette über die Bundle-ID.
    @Test func fallbacks() async {
        let f = Fake()
        f.parents = [500: 300]
        f.apps = [300: "dev.example.term"]
        f.titles = ["shop — zsh"]
        let out = await JumpLadder.run(SessionLocation(pid: 500, tty: "/dev/ttys004"), folderName: "shop", actions: f)
        #expect(out.steps == [.window, .app])
        #expect(!f.calls.contains { $0.hasPrefix("focus") })

        let g = Fake()
        g.apps = [900: "com.mitchellh.ghostty"]
        let none = await JumpLadder.run(SessionLocation(pid: 500, tty: "/dev/ttys004"), folderName: nil, actions: g)
        #expect(none.steps.isEmpty && none.host == nil)
        let byID = await JumpLadder.run(SessionLocation(pid: 500, bundleID: "com.mitchellh.ghostty"), folderName: nil, actions: g)
        #expect(byID.steps == [.app] && byID.host?.pid == 900)
    }
}
