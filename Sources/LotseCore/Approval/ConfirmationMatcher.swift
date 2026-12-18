import Foundation

/// `expired`: keine Antwort, bis die Frage ablief (nicht dasselbe wie ein Nein des Nutzers).
public enum ConfirmationAnswer: Equatable, Sendable { case yes, yesAlways, no, other(String), expired }

/// Feste Wortliste, kein Modell. Im Zweifel gewinnt Nein. Wörter aller Sprachen (de, en, fr, it, es) gelten immer: Man
/// antwortet manchmal in einer anderen Sprache als der eingestellten, und die Listen überschneiden sich nicht gefährlich.
public enum ConfirmationMatcher {
    static let yesWords: Set<String> = [
        "ja", "jo", "jep", "klar", "ok", "okay",  // de
        "yes", "yeah", "yep", "sure",  // en
        "oui", "ouais",  // fr
        "si", "sì", "certo",  // it
        "sí", "claro", "vale",  // es
    ]
    static let noWords: Set<String> = [
        "nein", "nö", "nicht", "stopp", "abbrechen",  // de
        "no", "nope", "not", "stop", "cancel",  // en, it, es
        "non", "pas", "annuler", "arrête", "arrete",  // fr
        "annulla", "ferma", "basta",  // it
        "cancela", "cancelar", "para",  // es
    ]
    /// „immer“ in jeder Sprache: macht aus dem Ja ein „Ja, immer“.
    static let alwaysWords: Set<String> = ["immer", "always", "toujours", "sempre", "siempre"]

    static let fillers: Set<String> = alwaysWords.union([
        "bitte", "mach", "los", "gerne", "das", "danke",  // de
        "please", "do", "it", "go", "ahead", "thanks",  // en
        "s", "il", "te", "plaît", "plait", "vas", "y", "fais", "le", "merci",  // fr
        "per", "favore", "fallo", "pure", "va", "bene", "grazie",  // it
        "por", "favor", "hazlo", "adelante", "gracias",  // es
    ])

    public static func match(_ transcript: String) -> ConfirmationAnswer {
        let words = transcript.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        guard let first = words.first else { return .no }
        if words.count > 4 { return .other(transcript.trimmingCharacters(in: .whitespacesAndNewlines)) }
        if noWords.contains(first) { return .no }
        guard yesWords.contains(first) else { return .other(transcript.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let rest = words.dropFirst()
        if rest.contains(where: noWords.contains) { return .no }
        // Nach dem Ja-Wort nur diese Füllwörter; alles andere ist eine neue Anweisung.
        if !rest.allSatisfy(fillers.contains) { return .other(transcript.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return rest.contains(where: alwaysWords.contains) ? .yesAlways : .yes
    }
}
