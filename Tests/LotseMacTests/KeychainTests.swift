import Foundation
import LotseCore
import Testing
@testable import LotseMac

/// Ohne Schlüsselbund: nur die Namensregel, die vor jedem Zugriff greift.
@Suite struct KeychainTests {
    @Test func onlySecretNamesAreSecrets() {
        #expect(Keychain.isSecretName("TRACKER_TOKEN") && Keychain.isSecretName("_a1"))
        #expect(!Keychain.isSecretName("1a") && !Keychain.isSecretName("a-b") && !Keychain.isSecretName(""))
        let mark = Keychain.HomeMark.account(LotseHome(root: URL(fileURLWithPath: "/Users/beispiel/.lotse")))
        #expect(mark == "lotse-home:/Users/beispiel/.lotse" && !Keychain.isSecretName(mark))
        #expect(Keychain.secretNames(["b", mark, "A"]) == ["A", "b"])
    }

    /// Die Marke ist über `${…}` nicht lesbar: `lookup`/`get` antworten für Nicht-Secret-Namen „fehlt“, ohne zu suchen.
    @Test func markIsNeverResolved() {
        let mark = Keychain.HomeMark.account(LotseHome(root: URL(fileURLWithPath: "/Users/beispiel/.lotse")))
        #expect(Keychain.get(mark) == nil)
        guard case .success(nil) = Keychain.lookup(mark) else { Issue.record("Marke gelesen"); return }
        let resolver = VariableResolver(lookups: [Keychain.get])
        #expect(throws: VariableError.missing(mark)) { try resolver.resolve("${\(mark)}") }
        #expect(throws: Keychain.Failure.self) { try Keychain.set(mark, value: "x") }
        #expect(throws: Keychain.Failure.self) { try Keychain.delete(mark) }
    }
}
