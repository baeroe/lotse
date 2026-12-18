import Foundation
import LotseCore
import Security

/// API-Schlüssel für Cloud-Modelle im Prüfstand: erst die Umgebung (`ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, `GEMINI_API_KEY`),
/// dann der Schlüsselbund (Dienst `dev.hauss.lotse`, Konto = derselbe Name, wie in der App). Je Anbieter einmal gelesen.
/// Werte landen nie in Ausgaben, results.json, summary.md oder Traces.
final class BenchKeys: @unchecked Sendable {
    private let environment: [String: String]
    private let keychain: @Sendable (String) -> String?
    private let lock = NSLock()
    private var cache: [ModelProvider: String?] = [:]

    init(environment: [String: String] = ProcessInfo.processInfo.environment,
         keychain: @escaping @Sendable (String) -> String? = BenchKeys.keychainValue) {
        self.environment = environment
        self.keychain = keychain
    }

    func key(_ provider: ModelProvider) -> String? {
        guard let name = provider.keyName else { return nil }
        return lock.withLock {
            if let hit = cache[provider] { return hit }
            let env = environment[name]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = env?.isEmpty == false ? env : keychain(name)
            cache[provider] = .some(value)
            return value
        }
    }

    /// Generisches Passwort `dev.hauss.lotse`/`name` (das legt `security add-generic-password -s dev.hauss.lotse -a NAME -w`
    /// bzw. der Reiter Allgemein an). Nicht da oder nicht lesbar: nil.
    static let keychainValue: @Sendable (String) -> String? = { name in
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: "dev.hauss.lotse", kSecAttrAccount: name,
            kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
