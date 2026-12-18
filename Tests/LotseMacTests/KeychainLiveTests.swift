import Foundation
import Security
import Testing
@testable import LotseMac

@Suite("Live", .enabled(if: ProcessInfo.processInfo.environment["LOTSE_LIVE"] == "1"))
struct KeychainLiveTests {
    @Test func roundTrip() throws {
        let name = "lotse_test_" + UUID().uuidString.replacingOccurrences(of: "-", with: "_")
        do { try Keychain.set(name, value: "geheim-1") } catch let failure as Keychain.Failure {
            // Nur "gesperrt/nicht verfügbar" ist ein sichtbarer Skip; jeder andere Fehler schlägt fehl.
            let gate: Set<OSStatus> = [errSecInteractionNotAllowed, errSecNotAvailable, errSecAuthFailed,
                                       errSecUserCanceled, errSecNoSuchKeychain]
            if gate.contains(failure.status) { try Test.cancel("Schlüsselbund nicht nutzbar (Status \(failure.status))") }
            throw failure
        }
        defer { try? Keychain.delete(name) }
        #expect(Keychain.get(name) == "geheim-1")
        try Keychain.set(name, value: "geheim-2")
        #expect(Keychain.get(name) == "geheim-2")
        // Lange Schlüssel (OpenAI-Projektschlüssel rund 164 Zeichen) kommen ungekürzt zurück.
        let long = "sk-proj-" + String(repeating: "aB3_-", count: 40)
        try Keychain.set(name, value: long)
        #expect(Keychain.get(name) == long)
        #expect(Keychain.names().contains(name))
        try Keychain.delete(name)
        #expect(Keychain.get(name) == nil)
        #expect(!Keychain.names().contains(name))
    }
}
