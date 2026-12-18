import Foundation
import LotseCore
import Testing
@testable import LotseMCP

/// Startet den echten Test-Server `EchoMCPServer` als Kindprozess.
@Suite(.timeLimit(.minutes(1)))
struct SDKConnectorStdioTests {
    static let buildDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".build/debug")
    static let built = FileManager.default.isExecutableFile(atPath: buildDir.appendingPathComponent("EchoMCPServer").path)

    private func connect(_ command: String = "EchoMCPServer", args: [String] = [], env: [String: String] = [:],
                         connector: SDKConnector = SDKConnector()) async throws -> SDKSession {
        let config = MCPServerConfig(name: "echo", transport: .stdio(command: command, args: args, env: env))
        let s = try await connector.connect(config, environment: ["PATH": "/usr/bin:/bin:" + Self.buildDir.path])
        return try #require(s as? SDKSession)
    }

    private static func alive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

    private static func gone(_ pid: pid_t, within: Duration) async -> Bool {
        let end = ContinuousClock.now + within
        while ContinuousClock.now < end {
            if !alive(pid) { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return !alive(pid)
    }

    @Test(.enabled(if: built, "erst swift build")) func envIsPassedAndCommandFoundViaPath() async throws {
        let s = try await connect(env: ["X": "1"])
        let r = try await s.callTool(name: "env", arguments: .object(["name": .string("X")]))
        #expect(r.text == "1")
        await s.close()
    }

    @Test func unknownCommandThrowsFast() async {
        let start = ContinuousClock.now
        await #expect {
            _ = try await connect("gibt-es-nicht")
        } throws: { String(describing: $0).contains("gibt-es-nicht") }
        #expect(ContinuousClock.now - start < .seconds(10))
    }

    @Test(.enabled(if: built, "erst swift build")) func closeEndsProcess() async throws {
        let s = try await connect()
        let pid = try #require(s.process?.pid)
        #expect(Self.alive(pid))
        await s.close()
        #expect(await Self.gone(pid, within: .seconds(2)))
    }

    @Test(.enabled(if: built, "erst swift build")) func killedProcessMakesCallThrow() async throws {
        let s = try await connect()
        let pid = try #require(s.process?.pid)
        kill(pid, SIGKILL)
        await #expect(throws: (any Error).self) {
            _ = try await s.callTool(name: "echo", arguments: .object(["text": .string("x")]))
        }
        await s.close()
    }

    /// Ein Server, der nie antwortet (hängender Download), darf Lotse nicht aufhalten; sein Prozess wird beendet.
    @Test func hangingServerTimesOutAndIsKilled() async throws {
        let marker = "sleep 30.\(Int.random(in: 100_000...999_999))"   // eindeutig, trifft Shell und Enkel
        let start = ContinuousClock.now
        await #expect(throws: (any Error).self) {
            _ = try await connect("/bin/sh", args: ["-c", "\(marker); true"], connector: SDKConnector(connectTimeout: .seconds(1)))
        }
        #expect(ContinuousClock.now - start < .seconds(5))
        // Auch der Enkel `sleep` (eigene Prozessgruppe) ist weg.
        try await Task.sleep(for: .milliseconds(200))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-f", marker]
        p.standardOutput = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        #expect(p.terminationStatus == 1)   // 1 = kein Prozess gefunden
    }

    /// Fehlerausgabe landet nur in der Meldung (der Manager schwärzt sie), nicht im Log.
    @Test func failedStartReportsStderrTail() async {
        await #expect {
            _ = try await connect("/bin/sh", args: ["-c", "echo Token fehlt >&2; exit 1"])
        } throws: { String(describing: $0).contains("Token fehlt") }
    }
}
