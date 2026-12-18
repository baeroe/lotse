import Foundation
import LotseCore
import Security

/// Secrets für mcp.json (`${NAME}`, Konto = NAME) als generische Passwörter unter dem einen Lotse-Dienst `dev.hauss.lotse`.
/// Nur Konten nach der Namensregel (`isSecretName`) sind Secrets: nur sie werden gelistet, gelesen, gesetzt und gelöscht.
/// Daneben liegt unter demselben Dienst die Marke des Zuhauses (`HomeMark`, Konto `lotse-home:<pfad>`), die so weder im
/// Reiter noch als `${…}` erreichbar ist. Fehlertexte nennen nur Namen und Statuscodes, nie Werte.
public nonisolated enum Keychain {
    public static let service = "dev.hauss.lotse"

    public struct Failure: Error, CustomStringConvertible {
        public let name: String
        public let status: OSStatus
        public var description: String { L("Schlüsselbund: %@ (Status %@)", name, "\(status)") }
    }

    /// Name eines Secrets: Buchstaben, Ziffern und _, nicht mit einer Ziffer beginnend.
    public static func isSecretName(_ name: String) -> Bool { name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil }

    /// Aus allen Konten des Dienstes die Secrets, sortiert.
    static func secretNames(_ accounts: [String]) -> [String] { accounts.filter(isSecretName).sorted() }

    private static func query(_ account: String? = nil) -> [CFString: Any] {
        var q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service]
        if let account { q[kSecAttrAccount] = account }
        return q
    }

    /// Unterscheidet "fehlt" (`.success(nil)`) von "nicht lesbar" (gesperrt, nicht verfügbar). Kein Secret-Name: fehlt.
    public static func lookup(_ name: String) -> Result<String?, Failure> {
        guard isSecretName(name) else { return .success(nil) }
        return read(name)
    }

    public static func get(_ name: String) -> String? {
        if case .success(let value) = lookup(name) { value } else { nil }
    }

    public static func set(_ name: String, value: String) throws {
        guard isSecretName(name) else { throw Failure(name: name, status: errSecParam) }
        try write(name, value: value)
    }

    public static func delete(_ name: String) throws {
        guard isSecretName(name) else { throw Failure(name: name, status: errSecParam) }
        let status = SecItemDelete(query(name) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(name: name, status: status) }
    }

    public static func names() -> [String] {
        var q = query()
        q[kSecReturnAttributes] = true
        q[kSecMatchLimit] = kSecMatchLimitAll
        var items: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &items) == errSecSuccess,
              let list = items as? [[String: Any]] else { return [] }
        return secretNames(list.compactMap { $0[kSecAttrAccount as String] as? String })
    }

    private static func read(_ account: String) -> Result<String?, Failure> {
        var q = query(account)
        q[kSecReturnData] = true
        q[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        switch status {
        case errSecSuccess: return .success((item as? Data).flatMap { String(data: $0, encoding: .utf8) })
        case errSecItemNotFound: return .success(nil)
        default: return .failure(Failure(name: account, status: status))
        }
    }

    private static func write(_ account: String, value: String) throws {
        let data = Data(value.utf8)
        var status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query(account)
            add[kSecValueData] = data
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(name: account, status: status) }
    }

    /// Marke „Zuhause schon einmal eingerichtet“ (`HomeSetup`), je Pfad ein Konto, das nie ein Secret-Name sein kann.
    public struct HomeMark: HomeMarking {
        public init() {}
        public static func account(_ home: LotseHome) -> String { "lotse-home:" + home.root.path }
        public func isMarked(_ home: LotseHome) throws -> Bool {
            switch Keychain.read(Self.account(home)) {
            case .success(let value): return value != nil
            case .failure(let error): throw error
            }
        }
        public func mark(_ home: LotseHome) throws { try Keychain.write(Self.account(home), value: "1") }
    }
}
