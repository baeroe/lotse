import Foundation
import Testing
@testable import LotseMac

@Suite(.enabled(if: ProcessInfo.processInfo.environment["LOTSE_LIVE"] == "1"
    && FileManager.default.isExecutableFile(atPath: "/usr/bin/say")))
struct SpeechEngineLiveTests {
    @Test func transcribesGermanSpeechFile() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-\(UUID().uuidString).aiff")
        defer { try? FileManager.default.removeItem(at: url) }

        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", "Anna", "-o", url.path, "Klick auf Senden"]
        do { try say.run() } catch { try Test.cancel("say nicht startbar: \(error)") }
        say.waitUntilExit()
        guard say.terminationStatus == 0 else { try Test.cancel("say endete mit \(say.terminationStatus)") }

        let text = try await SpeechEngine().transcribe(file: url, locale: Locale(identifier: "de_DE"))
        #expect(text.lowercased().contains("senden"))
    }
}
