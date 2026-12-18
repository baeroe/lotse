import Foundation

/// Adressen im Netz: nur http und https mit Host (Kontextzeile).
public enum WebAddress {
    /// Die Adresse, wenn sie http/https mit Host ist; sonst nil (file:, about:, javascript:, ohne Host).
    public static func url(_ text: String) -> URL? {
        guard let c = URLComponents(string: text), let scheme = c.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = c.host, !host.isEmpty, let url = c.url else { return nil }
        return url
    }
}
