import Foundation
import Testing
@testable import LotseMCP

struct ShellEnvironmentTests {
    @Test func parseAfterMarker() {
        let data = Data("Begrüßung\n__LOTSE_ENV__\0A=1\0B=x=y\0PATH=/a:/b\0".utf8)
        #expect(ShellEnvironment.parse(data) == ["A": "1", "B": "x=y", "PATH": "/a:/b"])
    }

    @Test func parseWithoutMarker() {
        #expect(ShellEnvironment.parse(Data("A=1\0".utf8)).isEmpty)
    }

    @Test func parseKeepsNewlineInValue() {
        let data = Data("__LOTSE_ENV__\0A=eins\nzwei\0B=2\0".utf8)
        #expect(ShellEnvironment.parse(data) == ["A": "eins\nzwei", "B": "2"])
    }

    @Test func captureContainsPath() async {
        let env = await ShellEnvironment.capture(shell: "/bin/sh")
        #expect(env["PATH"] != nil)
    }

    @Test func captureFallsBackToProcessEnvironment() async {
        let env = await ShellEnvironment.capture(shell: "/gibt/es/nicht")
        #expect(env == ProcessInfo.processInfo.environment)
    }
}

extension ShellEnvironmentTests {
    /// Eine frisch geschriebene ausführbare Datei prüft macOS bei ihrem ersten Start (rund 0,2 s, unter der Last paralleler Tests
    /// mehr als 0,5 s). Ein Probelauf mit `--warm-up` endet sofort; danach misst ein kurzes Zeitlimit nur noch das Skript.
    private func script(_ body: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-sh-\(UUID().uuidString).sh")
        try ("#!/bin/sh\n[ \"$1\" = --warm-up ] && exit 0\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        let warmUp = try Process.run(url, arguments: ["--warm-up"])
        warmUp.waitUntilExit()
        return url
    }

    @Test func captureReadsShellOutput() async throws {
        let sh = try script("printf '__LOTSE_ENV__\\0FOO=bar\\0'")
        defer { try? FileManager.default.removeItem(at: sh) }
        #expect(await ShellEnvironment.capture(shell: sh.path)["FOO"] == "bar")
    }

    @Test func captureIgnoresOutputBeforeMarker() async throws {
        let sh = try script("echo junk; printf '__LOTSE_ENV__\\0FOO=bar\\0'")
        defer { try? FileManager.default.removeItem(at: sh) }
        let env = await ShellEnvironment.capture(shell: sh.path)
        #expect(env == ["FOO": "bar"])
    }

    @Test func hangingShellIsKilledWithItsGroup() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-hang-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // Ignoriert SIGTERM samt Enkel (sleep erbt das Ignorieren): nur SIGKILL der Gruppe hilft.
        let sh = try script("trap '' TERM; echo $$ > \(dir.path)/shell; sleep 30 & echo $! > \(dir.path)/sleep; wait")
        defer { try? FileManager.default.removeItem(at: sh) }
        let started = ContinuousClock.now
        let env = await ShellEnvironment.capture(shell: sh.path, timeout: .milliseconds(500))
        #expect(env == ProcessInfo.processInfo.environment)
        #expect(ContinuousClock.now - started < .seconds(5))
        for name in ["shell", "sleep"] {
            let text = try String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)
            let pid = try #require(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
            var gone = false
            for _ in 0..<100 where !gone {
                gone = kill(pid, 0) == -1 && errno == ESRCH
                if !gone { try await Task.sleep(for: .milliseconds(20)) }
            }
            #expect(gone, "\(name) (pid \(pid)) lebt noch")
            #expect(killpg(pid, 0) == -1, "Gruppe \(pid) lebt noch")
        }
    }
}
