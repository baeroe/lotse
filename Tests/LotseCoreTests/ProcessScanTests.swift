import Foundation
import Testing
@testable import LotseCore

@Suite struct ProcessScanTests {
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

    /// Liest nur den eigenen Prozess (Argumente, Eltern), nichts anderes.
    @Test func readsOwnProcess() throws {
        let pid = getpid()
        let args = try #require(ProcessScan.arguments(pid))
        #expect(!args.argv.isEmpty)
        #expect(ProcessScan.isAlive(pid))
        #expect(!ProcessScan.isAlive(0))
        #expect(ProcessScan.ancestors(of: pid).first == getppid() || getppid() == 1)
        #expect(ProcessScan.bsdInfo(pid) != nil)
    }
}
