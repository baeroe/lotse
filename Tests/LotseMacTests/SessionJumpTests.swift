import Foundation
import Testing
@testable import LotseCore
@testable import LotseMac

@Suite struct SessionJumpTests {
    /// AppleScript nur mit geprüftem tty: nichts, was das Skript verlassen könnte; nur Lese- und Fokus-Befehle.
    @Test func focusScriptsAreSafe() throws {
        #expect(SystemJumpActions.focusScript(bundleID: "com.mitchellh.ghostty", tty: #"/dev/ttys1" & (do shell script "x") & ""#) == nil)
        #expect(SystemJumpActions.focusScript(bundleID: "dev.example.term", tty: "/dev/ttys001") == nil)
        for id in JumpLadder.scriptable.keys {
            let script = try #require(SystemJumpActions.focusScript(bundleID: id, tty: "/dev/ttys001"))
            #expect(script.contains(#""/dev/ttys001""#))
            for banned in ["input text", "send key", "do script", "do shell script", "write text", "keystroke"] {
                #expect(!script.contains(banned))
            }
        }
    }
}
