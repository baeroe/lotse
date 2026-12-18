import Foundation
import Testing
@testable import LotseCore

/// Sprachen (V2 Aufgabe 9): Katalog vollständig, Sprachwahl, Bundle je Sprache, Prompt- und Datumsfassung.
@Suite struct LocalizationTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    struct Catalog: Decodable {
        struct Unit: Decodable { var state: String; var value: String }
        struct Localization: Decodable { var stringUnit: Unit }
        struct Entry: Decodable { var localizations: [String: Localization]? }
        var sourceLanguage: String
        var strings: [String: Entry]
    }

    static func catalog() throws -> Catalog {
        let url = root.appendingPathComponent("Sources/LotseCore/Resources/Localizable.xcstrings")
        return try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: url))
    }

    /// `%@`, `%lld`, `%1$@` …; positionsunabhängig sortiert (eine Übersetzung darf umstellen).
    static func placeholders(_ s: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: #"%(?:\d+\$)?(?:lld|ld|d|@)"#)
        let ns = s as NSString
        return regex.matches(in: s, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range).replacingOccurrences(of: #"\d+\$"#, with: "", options: .regularExpression) }
            .sorted()
    }

    @Test func everyKeyIsTranslatedInAllLanguagesWithTheSamePlaceholders() throws {
        let catalog = try Self.catalog()
        #expect(catalog.sourceLanguage == "de")
        #expect(catalog.strings.count > 400)
        for (key, entry) in catalog.strings {
            for lang in AppLanguage.allCases {
                let unit = entry.localizations?[lang.rawValue]?.stringUnit
                #expect(unit?.state == "translated", "\(lang.rawValue) fehlt: \(key)")
                let value = unit?.value ?? ""
                #expect(!value.trimmingCharacters(in: .whitespaces).isEmpty, "\(lang.rawValue) leer: \(key)")
                #expect(Self.placeholders(value) == Self.placeholders(key), "\(lang.rawValue) Platzhalter: \(key) → \(value)")
            }
        }
    }

    /// Jeder Schlüssel in `L("…")`, `L10n.string("…")`, `L10n.format("…")` und `HomeEditor.Failure.text("…")` (auch kurz
    /// `.text("…")`, nicht im Echo-Testserver: dort ist `.text` MCP-Inhalt) steht im Katalog (sonst bliebe er deutsch).
    @Test func everyKeyInTheSourcesIsInTheCatalog() throws {
        let keys = Set(try Self.catalog().strings.keys)
        let regex = try NSRegularExpression(pattern: #"(?<![\w.])(?:L|L10n\.string|L10n\.format|HomeEditor\.Failure\.text|Failure\.text|\.text)\(\s*"((?:[^"\\\n]|\\.)*)""#)
        let sources = Self.root.appendingPathComponent("Sources")
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)!
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" && !$0.path.contains("/EchoMCPServer/") }
        #expect(files.count > 50)
        var missing: [String] = []
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let ns = text as NSString
            for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let raw = ns.substring(with: m.range(at: 1))
                let key = raw.replacingOccurrences(of: #"\""#, with: "\"").replacingOccurrences(of: #"\\"#, with: "\\")
                    .replacingOccurrences(of: #"\n"#, with: "\n")
                if !keys.contains(key) { missing.append("\(file.lastPathComponent): \(key)") }
            }
        }
        #expect(missing.isEmpty, "\(missing)")
    }

    /// „Verwerfen“ (löscht bzw. setzt zurück) darf in keiner Sprache wie „Abbrechen“ oder „Schließen“ heißen.
    @Test func destructiveLabelsDifferFromCancel() {
        for lang in AppLanguage.allCases {
            let discard = L10n.string("Verwerfen", language: lang)
            #expect(discard != L10n.string("Abbrechen", language: lang) && discard != L10n.string("Schließen", language: lang), "\(lang)")
            #expect(L10n.string("Ablehnen", language: lang) != L10n.string("Abbrechen", language: lang), "\(lang)")
        }
        #expect(L10n.string("Verwerfen", language: .fr) == "Rejeter")
    }

    @Test func languageCodes() {
        #expect(AppLanguage(code: "de") == .de)
        #expect(AppLanguage(code: "de-DE") == .de)
        #expect(AppLanguage(code: "de_CH") == .de)
        #expect(AppLanguage(code: "fr-CA") == .fr)
        #expect(AppLanguage(code: "es-419") == .es)
        #expect(AppLanguage(code: "pt-BR") == nil)
        #expect(AppLanguage(code: "") == nil)
    }

    /// Standard der Einstellung: erste unterstützte Systemsprache, sonst Englisch.
    @Test func defaultFollowsTheSystemLanguage() {
        #expect(AppLanguage.preferred(["it-IT", "de-DE"]) == .it)
        #expect(AppLanguage.preferred(["pt-BR", "es-MX", "en-US"]) == .es)
        #expect(AppLanguage.preferred(["ja-JP", "pt-PT"]) == .en)
        #expect(AppLanguage.preferred([]) == .en)
        #expect(Settings().language == AppLanguage.preferred().rawValue)
    }

    @Test func settingsKeepGermanAndNormalizeOldCodes() throws {
        func decode(_ json: String) throws -> Settings { try JSONDecoder().decode(Settings.self, from: Data(json.utf8)) }
        #expect(try decode(#"{"language":"de"}"#).language == "de")
        #expect(try decode(#"{"language":"de-DE"}"#).language == "de")
        #expect(try decode(#"{"language":"fr-CA"}"#).appLanguage == .fr)
        #expect(try decode(#"{"language":"xx"}"#).language == AppLanguage.preferred().rawValue)
    }

    /// Die Sprache wählt Lotse selbst: das Bundle der Sprache, unabhängig von der Systemsprache.
    @Test func bundleOfTheChosenLanguage() {
        #expect(L10n.bundle(for: .fr) != nil)
        #expect(L10n.string("Allgemein", language: .de) == "Allgemein")
        #expect(L10n.string("Allgemein", language: .en) == "General")
        #expect(L10n.string("Allgemein", language: .fr) == "Général")
        #expect(L10n.string("Allgemein", language: .it) == "Generali")
        #expect(L10n.string("Einstellungen …", language: .es) == "Ajustes…")
        #expect(L10n.format("%lld Tools", language: .en, [3]) == "3 tools")
        #expect(L10n.format("Tool „%@“", language: .fr, ["wetter"]) == "Outil « wetter »")
        #expect(L10n.format("%1$@ und %2$@ enthalten beide Einstellungen. Lotse nutzt %2$@ und lässt %1$@ unverändert.",
                            language: .en, ["a", "b"]) == "a and b both contain settings. Lotse uses b and leaves a unchanged.")
        // Unbekannter Schlüssel: der deutsche Text selbst.
        #expect(L10n.string("Gibt es nicht", language: .it) == "Gibt es nicht")
        #expect(L10n.lookup("Gibt es nicht", language: .it) == nil)
    }

    @Test func speechLocaleUsesTheSystemRegionOnlyForTheSameLanguage() {
        #expect(AppLanguage.de.speechLocale(current: Locale(identifier: "de_CH")).identifier == "de-CH")
        #expect(AppLanguage.de.speechLocale(current: Locale(identifier: "en_US")).identifier == "de-DE")
        #expect(AppLanguage.en.speechLocale(current: Locale(identifier: "en_GB")).identifier == "en-GB")
        #expect(AppLanguage.fr.speechLocale(current: Locale(identifier: "de_DE")).identifier == "fr-FR")
        #expect(AppLanguage.es.speechLocale(current: Locale(identifier: "it_IT")).identifier == "es-ES")
    }

    @Test func nativeNames() {
        #expect(AppLanguage.allCases.map(\.nativeName) == ["Deutsch", "English", "Français", "Italiano", "Español"])
    }

    /// Deutsch hat die deutsche Fassung, alle anderen die englische mit „Answer in …“.
    @Test func promptVariantPerLanguage() {
        #expect(SystemPrompt.Variant.forLanguage("de") == .de)
        for code in ["en", "fr", "it", "es"] { #expect(SystemPrompt.Variant.forLanguage(code) == .en) }
        #expect(SystemPrompt.make(instructions: "", memory: [], language: "de").hasSuffix("Antworte auf Deutsch."))
        #expect(SystemPrompt.make(instructions: "", memory: [], language: "en").hasSuffix("Answer in English."))
        #expect(SystemPrompt.make(instructions: "", memory: [], language: "fr").hasSuffix("Answer in French."))
        #expect(SystemPrompt.make(instructions: "", memory: [], language: "it").hasSuffix("Answer in Italian."))
        #expect(SystemPrompt.make(instructions: "", memory: [], language: "es").hasSuffix("Answer in Spanish."))
    }

    /// Zeitzeile im Datumsformat der Sprache, Bezeichnung in der Fassung des Prompts.
    @Test func timeLinePerLanguage() {
        let date = ISO8601DateFormatter().date(from: "2026-12-16T08:12:40+01:00")!
        let berlin = TimeZone(identifier: "Europe/Berlin")!
        #expect(ContextLine.now(date, language: "de", timeZone: berlin) == "[Jetzt: Mittwoch, 16.12.2026, 08:12]")
        #expect(ContextLine.now(date, language: "en", timeZone: berlin) == "[Now: Wednesday, 12/16/2026, 08:12]")
        #expect(ContextLine.now(date, language: "fr", timeZone: berlin) == "[Now: mercredi 16/12/2026 08:12]")
        #expect(ContextLine.now(date, language: "it", timeZone: berlin) == "[Now: mercoledì 16/12/2026, 08:12]")
        #expect(ContextLine.now(date, language: "es", timeZone: berlin) == "[Now: miércoles, 16/12/2026, 8:12]")
        // Erzwungene Fassung (Prüfstand `--prompt de`): Bezeichnung deutsch, Datum weiter nach Sprache.
        #expect(ContextLine.now(date, language: "en", timeZone: berlin, variant: .de) == "[Jetzt: Wednesday, 12/16/2026, 08:12]")
    }

    @Test func contextLinePerPromptVariant() {
        let c = FrontContext(app: "Safari", window: "Start \"x\"", selectedText: "Hallo", url: "https://example.com/a")
        #expect(ContextLine.make(c) == "[Kontext: App „Safari“, Fenster „Start \\\"x\\\"“, URL „https://example.com/a“, Auswahl: „Hallo“]")
        #expect(ContextLine.make(c, variant: .en)
            == "[Context: app \"Safari\", window \"Start \\\"x\\\"\", URL \"https://example.com/a\", selection: \"Hallo\"]")
    }

    /// Ja/Nein in jeder Sprache, egal welche eingestellt ist.
    @Test func confirmationWordsInAllLanguages() {
        for yes in ["ja", "yes", "oui", "sì", "si", "sí", "claro", "certo", "ok"] { #expect(ConfirmationMatcher.match(yes) == .yes, "\(yes)") }
        for no in ["nein", "no", "non", "nope", "annulla", "cancela", "annuler"] { #expect(ConfirmationMatcher.match(no) == .no, "\(no)") }
        #expect(ConfirmationMatcher.match("oui, vas-y") == .yes)
        #expect(ConfirmationMatcher.match("sì, per favore") == .yes)
        #expect(ConfirmationMatcher.match("sí, por favor") == .yes)
        for polite in ["ja danke", "yes thanks", "oui merci", "sì grazie", "sí gracias"] { #expect(ConfirmationMatcher.match(polite) == .yes, "\(polite)") }
        #expect(ConfirmationMatcher.match("nein danke") == .no && ConfirmationMatcher.match("no thanks") == .no)
        #expect(ConfirmationMatcher.match("yes, always") == .yesAlways)
        #expect(ConfirmationMatcher.match("oui toujours") == .yesAlways)
        #expect(ConfirmationMatcher.match("sì sempre") == .yesAlways)
        #expect(ConfirmationMatcher.match("sí siempre") == .yesAlways)
        #expect(ConfirmationMatcher.match("yes, but no") == .no)
        #expect(ConfirmationMatcher.match("oui, mais l'autre") == .other("oui, mais l'autre"))
    }

    /// Der Schutz prüft die gewählte Sprache zuerst, erkennt aber alle.
    @Test func actionClaimLanguagesStartWithTheChosenOne() {
        #expect(ActionClaim.languages(first: "fr").map(\.code) == ["fr", "de", "en", "it", "es"])
        #expect(ActionClaim.languages(first: "de-DE").first?.code == "de")
        #expect(ActionClaim.languages(first: "xx").map(\.code) == ["de", "en", "fr", "it", "es"])
    }
}
