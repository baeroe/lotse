import Foundation

/// Mitgeschriebener Text beim Zuhören: `stable` steht fest, `volatile` kann sich noch ändern (die Insel zeigt ihn gedämpft).
/// Apple liefert das selbst (endgültige und vorläufige Ergebnisse), der Endpunkt über `InterimAgreement`. Der Erzeuger setzt
/// die Leerzeichen; `text` hängt beide Teile nur aneinander.
public struct LiveTranscript: Equatable, Sendable, ExpressibleByStringLiteral {
    public var stable: String
    public var volatile: String

    public init(stable: String = "", volatile: String = "") {
        self.stable = stable
        self.volatile = volatile
    }

    public init(stringLiteral value: String) { self.init(stable: value) }

    public var text: String { stable + volatile }
    public var isEmpty: Bool { text.allSatisfy(\.isWhitespace) }
}

/// Rückfrage als Karte (Insel-Entwurf): eine Zeile von Lotse (`title`, nie Modelltext), darunter gedämpft Werkzeug und Grund
/// (`detail`), dann die Argumente als Paare, immer sichtbar. `plain` ist dieselbe Frage als ein Text (VoiceOver).
public struct ConfirmCard: Equatable, Sendable, ExpressibleByStringLiteral {
    public struct Field: Equatable, Sendable {
        public var name: String
        public var value: String
        public init(_ name: String, _ value: String) { self.name = name; self.value = value }
    }

    public var title: String
    public var detail: String
    public var fields: [Field]
    public var plain: String

    public init(title: String, detail: String = "", fields: [Field] = [], plain: String? = nil) {
        self.title = title
        self.detail = detail
        self.fields = fields
        self.plain = plain ?? ([title, detail] + fields.map { "\($0.name): \($0.value)" }).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    public init(stringLiteral value: String) { self.init(title: value) }

    /// Längster Wert eines Arguments in der Karte (die Insel kürzt ihn zusätzlich auf zwei Zeilen in der Mitte).
    static let maxValue = 300

    /// Karte aus den Fakten der Aktion. Alles Fremde (Argumente, Namen) wird sichtbar gemacht (`visible`) und lang in der Mitte
    /// gekürzt, damit Anfang und Ende stehen bleiben (dort stünde ein angehängter Befehl).
    public static func make(for action: ActionDescription, reason: String = "") -> ConfirmCard {
        let title = visible(action.title ?? action.summary) + "?"
        let detail = [action.tool.map(visible), reason.isEmpty ? nil : visible(reason)].compactMap { $0 }.joined(separator: " · ")
        var fields: [Field] = []
        switch action.kind {
        case .mcp:
            if let text = action.text { fields = jsonFields(text) }
        case .script, .agentAnswer:
            for line in (action.text ?? "").split(separator: "\n", omittingEmptySubsequences: true) {
                if let colon = line.range(of: ": ") {
                    fields.append(Field(visible(String(line[..<colon.lowerBound])), cut(String(line[colon.upperBound...]))))
                } else {
                    fields.append(Field("", cut(String(line))))
                }
            }
        case .remember:
            if let text = action.text { fields = [Field(L("Text"), cut(text))] }
        case .openURL:
            if let host = action.url.flatMap({ URL(string: $0)?.host() }) { fields = [Field(L("Ziel"), visible(host))] }
        default:
            break
        }
        return ConfirmCard(title: title, detail: detail, fields: fields, plain: question(for: action, reason: reason))
    }

    /// Argumente eines MCP-Aufrufs (kompaktes JSON): je Schlüssel oben ein Paar, Texte ohne Anführungszeichen, alles andere als
    /// JSON. Kein Objekt: ein Paar ohne Namen mit dem ganzen Text.
    static func jsonFields(_ text: String) -> [Field] {
        guard let data = text.data(using: .utf8), let value = try? JSONValue.parse(data),
              case .object(let object) = value else {
            return [Field("", cut(text))]
        }
        return object.keys.sorted().map { key in
            let shown: String
            switch object[key] {
            case .string(let s): shown = s
            case let other?: shown = (try? other.encoded()).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            case nil: shown = ""
            }
            return Field(visible(key), cut(shown))
        }
    }

    private static func cut(_ s: String) -> String { middleCut(visible(s), half: maxValue / 2) }

    /// Frage aus den Fakten als ein Text: Zusammenfassung, Grund der Einstufung, beim Merken der ganze Text (lang: Anfang und
    /// Ende), bei MCP und eigenen Tools die Argumente, beim Öffnen einer Adresse der Host extra.
    public static func question(for action: ActionDescription, reason: String = "") -> String {
        var lines = [visible(action.summary) + "?"]
        if !reason.isEmpty { lines.append(L("Grund: %@", visible(reason))) }
        if action.kind == .remember, let text = action.text {
            let shown = middleCut(visible(text))
            lines.append(shown == visible(text) ? L("Text: „%@“", shown) : L("Text: „%@“ (%lld Zeichen)", shown, text.count))
        }
        if action.kind == .mcp || action.kind == .script, let args = action.text { lines.append(L("Argumente: %@", middleCut(visible(args)))) }
        if action.kind == .openURL, let host = action.url.flatMap({ URL(string: $0)?.host() }) {
            lines.append(L("Ziel: %@", visible(host)))
        }
        return lines.joined(separator: "\n")
    }

    /// Lang: Anfang und Ende bleiben sichtbar (dort stünde ein angehängter Befehl).
    public static func middleCut(_ s: String, half: Int = 150) -> String {
        s.count > 2 * half ? "\(s.prefix(half)) … \(s.suffix(half))" : s
    }

    /// Nichts Unsichtbares in der Frage: Zeilenwechsel ⏎, sonst wie die Bestätigungsfenster (`ChangeText.visible`: Tab ␉,
    /// Unsichtbares ⍰, exotische Leerzeichen als normales).
    public static func visible(_ s: String) -> String {
        ChangeText.normalizedLines(s).map(ChangeText.visible).joined(separator: "⏎")
    }
}
