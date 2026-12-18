import Foundation
import os

/// Die Sprachen von Lotse (V2 Aufgabe 9). Eine Einstellung (`Settings.language`) gilt für Oberfläche, Spracherkennung,
/// Antwortsprache und Stimme.
public enum AppLanguage: String, CaseIterable, Codable, Sendable {
    case de, en, fr, it, es

    /// Ohne unterstützte Systemsprache.
    public static let fallback = AppLanguage.en

    /// „de“, „de-DE“, „de_CH“, „fr-CA“ → die Sprache; sonst nil.
    public init?(code: String) {
        let lang = Locale(identifier: code).language.languageCode?.identifier
            ?? String(code.prefix { $0.isLetter }).lowercased()
        self.init(rawValue: lang)
    }

    /// Ersetzt die bevorzugten Sprachen des Systems im Bereich (`$systemLanguages.withValue([...]) { … }`), für Tests:
    /// ohne fiele `Settings()` je nach Systemsprache anders aus.
    @TaskLocal public static var systemLanguages: [String]?

    /// Die erste unterstützte der bevorzugten Sprachen (Systemeinstellung), sonst Englisch.
    public static func preferred(_ languages: [String]? = nil) -> AppLanguage {
        (languages ?? systemLanguages ?? Locale.preferredLanguages).lazy.compactMap(AppLanguage.init(code:)).first ?? fallback
    }

    /// Name in der Sprache selbst (für die Auswahl: „Deutsch“, „Français“ …).
    public var nativeName: String {
        let name = Locale(identifier: rawValue).localizedString(forLanguageCode: rawValue) ?? rawValue
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    /// Region, wenn die Systemregion keine sinnvolle ist (Spracherkennung und Stimme brauchen eine).
    var defaultRegion: String {
        switch self {
        case .de: "DE"
        case .en: "US"
        case .fr: "FR"
        case .it: "IT"
        case .es: "ES"
        }
    }

    /// Locale für Spracherkennung und Stimme: die Systemregion, wenn das System dieselbe Sprache spricht (de-CH, en-GB),
    /// sonst die Standardregion der Sprache.
    public func speechLocale(current: Locale = .current) -> Locale {
        if current.language.languageCode?.identifier == rawValue, let region = current.region?.identifier {
            return Locale(identifier: "\(rawValue)-\(region)")
        }
        return Locale(identifier: "\(rawValue)-\(defaultRegion)")
    }
}

/// Texte für den Nutzer aus dem String Catalog `Localizable.xcstrings` (Schlüssel = deutscher Text). Die Sprache wählt
/// Lotse selbst (`L10n.language`), unabhängig von der Systemsprache: das Bundle der Sprache wird direkt geöffnet.
public enum L10n {
    private static let current = OSAllocatedUnfairLock(initialState: AppLanguage.de)
    private static let bundles = OSAllocatedUnfairLock(initialState: [AppLanguage: Bundle]())

    /// Sprache der Oberfläche. Die App setzt sie einmal beim Start aus den Einstellungen; bis dahin (und in Tests) Deutsch,
    /// die Quellsprache des Katalogs.
    public static var language: AppLanguage {
        get { current.withLock { $0 } }
        set { current.withLock { $0 = newValue } }
    }

    private final class BundleFinder {}

    /// Ressourcen-Bundle von LotseCore an denselben Stellen wie `Bundle.module` (in der App unter Contents/Resources, bei
    /// Werkzeugen und Tests neben der Programmdatei), aber ohne Absturz, wenn es fehlt: dann gelten die deutschen Schlüssel.
    private static let resources: Bundle? = {
        let name = "Lotse_LotseCore.bundle"
        let candidates = [Bundle.main.resourceURL, Bundle(for: BundleFinder.self).resourceURL, Bundle.main.bundleURL,
                          Bundle.main.executableURL?.deletingLastPathComponent()]
        return candidates.lazy.compactMap { $0.flatMap { Bundle(url: $0.appendingPathComponent(name)) } }.first
    }()

    /// Das Sprach-Bundle (`<code>.lproj`) im Ressourcen-Bundle von LotseCore.
    public static func bundle(for language: AppLanguage) -> Bundle? {
        if let b = bundles.withLock({ $0[language] }) { return b }
        guard let path = resources?.path(forResource: language.rawValue, ofType: "lproj"), let b = Bundle(path: path) else { return nil }
        bundles.withLock { $0[language] = b }
        return b
    }

    private static let missing = "\u{0}"

    /// Übersetzung von `key` oder nil, wenn der Katalog für diese Sprache keine hat.
    public static func lookup(_ key: String, language: AppLanguage) -> String? {
        guard let b = bundle(for: language) else { return nil }
        let s = b.localizedString(forKey: key, value: missing, table: "Localizable")
        return s == missing ? nil : s
    }

    /// Übersetzung in `language` (Standard: Oberflächensprache); fehlt sie, der Schlüssel selbst (deutsch).
    public static func string(_ key: String, language: AppLanguage? = nil) -> String {
        let lang = language ?? self.language
        return lookup(key, language: lang) ?? key
    }

    /// Mit Platzhaltern (`%@`, `%lld`) wie `String(format:)`.
    public static func format(_ key: String, language: AppLanguage? = nil, _ args: [any CVarArg]) -> String {
        let lang = language ?? self.language
        let template = string(key, language: lang)
        return args.isEmpty ? template : String(format: template, locale: Locale(identifier: lang.rawValue), arguments: args)
    }
}

/// Text für den Nutzer in der Oberflächensprache (`L10n`); Schlüssel ist der deutsche Text, Platzhalter `%@`/`%lld`.
public func L(_ key: String, _ args: any CVarArg...) -> String {
    L10n.format(key, args)
}
