import Foundation

/// Liste „Das musst du tun“ in Insel, Panel und Menü (Design-Nachtrag Leitstelle, Abschnitt 5).
public enum AttentionList {
    /// Unter dem Gesicht höchstens so viele Einträge, der Rest als „+N“.
    public static let limit = 4
    /// So lange steht die Liste nach kurzem Antippen der Sprechtaste.
    public static let tapSeconds = 3.0
    /// Kürzel für das Panel, wenn nichts eingestellt ist: ⌃⌥A.
    public static let defaultKey = PushToTalkKey(keyCode: 0, modifiers: PushToTalkKey.controlFlag | PushToTalkKey.optionFlag)

    public static func visible(_ items: [AttentionItem], limit: Int = AttentionList.limit) -> (shown: [AttentionItem], more: Int) {
        (Array(items.prefix(limit)), max(0, items.count - limit))
    }

    /// Die Liste ist unter dem Gesicht zu sehen: eingeschaltet, Einträge da, und Lotse hört zu (ohne offene Rückfrage; beim
    /// Loslassen geht sie mit der Aufnahme) oder die Sprechtaste wurde in Ruhe angetippt (`tapped`, nur solange die Insel ruht).
    public static func shown(mode: IslandMode, confirming: Bool, tapped: Bool, enabled: Bool, count: Int) -> Bool {
        guard enabled, count > 0 else { return false }
        switch mode {
        case .listening: return !confirming
        case .idle: return tapped
        default: return false
        }
    }

    /// Menüpunkt „Das musst du tun (N)“.
    public static func menuTitle(count: Int) -> String { L("Das musst du tun (%lld)", count) }

    /// Beschriftung einer direkten Antwort (Panel, Menü).
    public static func label(_ answer: AttentionItem.Answer) -> String {
        switch answer {
        case .allow: L("Erlauben")
        case .deny: L("Ablehnen")
        case .option(let i, let label): "\(i + 1) · \(label)"
        }
    }

    /// Tasten im Panel.
    public enum Key: Equatable, Sendable {
        case up, down, jump, allow, deny, option(Int), dismiss, close
    }

    /// Taste im Panel nach Tastencode (Pfeile, ↩, ⌫, Esc) bzw. getipptem Zeichen (Y/J/N, 1–4); mit ⌘/⌃/⌥ nichts.
    public static func key(keyCode: Int, characters: String, modifiers: UInt64) -> Key? {
        switch keyCode {
        case 126: return .up
        case 125: return .down
        case 36, 76: return .jump
        case 51, 117: return .dismiss
        case 53: return .close
        default: break
        }
        guard modifiers & (PushToTalkKey.commandFlag | PushToTalkKey.controlFlag | PushToTalkKey.optionFlag) == 0 else { return nil }
        switch characters.lowercased() {
        case "y", "j": return .allow
        case "n": return .deny
        case "1", "2", "3", "4": return .option(Int(characters)! - 1)
        default: return nil
        }
    }

    /// Direkte Antwort zu einer Taste, nur wenn der Eintrag sie anbietet.
    public static func answer(_ key: Key, for item: AttentionItem) -> AttentionItem.Answer? {
        item.answers.first { a in
            switch (key, a) {
            case (.allow, .allow), (.deny, .deny): true
            case (.option(let k), .option(let i, _)): k == i
            default: false
            }
        }
    }
}

extension AttentionList {
    /// Warum die Taste nicht als Kürzel für das Panel taugt; nil, wenn sie taugt. Nur Kombinationen mit ⌘ oder ⌃ bzw. F-Tasten.
    public static func keyProblem(_ key: PushToTalkKey, pushToTalk: PushToTalkKey? = nil) -> String? {
        if key.isModifierKey { return L("Bitte eine Kombination, z. B. ⌃⌥A.") }
        if let problem = key.problem { return problem }
        if let pushToTalk, key == pushToTalk { return L("Das ist schon die Sprechtaste.") }
        return nil
    }
}

extension AttentionList {
    /// Warum eine Antwort nicht ankam (Panel, Menü).
    public static func problemText(_ problem: SessionBook.AnswerProblem) -> String {
        switch problem {
        case .notOpen: L("Das ist nicht mehr offen.")
        case .notAnswerable: L("Das geht nur im Terminal. ↩ springt hin.")
        case .wrongAnswer: L("Diese Antwort passt hier nicht.")
        }
    }

    /// Fußzeile des Panels: welche Tasten gerade etwas tun.
    public static func keyHints(for item: AttentionItem?) -> String {
        var parts = [L("↩ springen")]
        if let item {
            if item.answers.contains(.allow) { parts.append(L("Y/N antworten")) }
            if item.answers.contains(where: { if case .option = $0 { true } else { false } }) {
                parts.append(L("1–%lld wählen", item.answers.count))
            }
        }
        parts += [L("⌫ abhaken"), L("Esc schließen")]
        return parts.joined(separator: " · ")
    }
}
