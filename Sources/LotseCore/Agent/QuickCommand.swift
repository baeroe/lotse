import Foundation

/// Befehle, die ohne Modell laufen (Design-Nachtrag Meldungen, Schritt 2; Leitstelle, Abschnitt 7): „öffne <App>“ und die
/// Leitstelle („Zeig mir den Agenten“, „Erlaub das“, „Lehn ab“, „Erledigt“), je in allen fünf Sprachen. Alles, was nicht genau
/// so aussieht (Adressen, Sätze, Fragen), geht ans Modell.
public enum QuickCommand: Equatable, Sendable {
    case openApp(String)
    case attention(Attention)

    public enum Attention: String, Equatable, Sendable { case jump, allow, deny, dismiss }

    /// Ganze Sätze je Befehl, klein, ohne Satzzeichen, Bindestriche als Leerzeichen, Apostroph als '.
    static let attentionPhrases: [Attention: Set<String>] = [
        .jump: [
            "zeig mir den agenten der mich braucht", "zeig mir den agenten", "zeig den agenten", "spring zum agenten", "spring hin",
            "bring mich hin", "show me the agent that needs me", "show me the agent", "go to the agent", "jump to the agent", "take me there",
            "montre moi l'agent qui a besoin de moi", "montre moi l'agent", "va à l'agent", "emmène moi", "mostrami l'agente che ha bisogno di me",
            "mostrami l'agente", "vai all'agente", "portami lì", "muéstrame el agente que me necesita", "muéstrame el agente",
            "ve al agente", "llévame allí",
        ],
        .allow: [
            "erlaub das", "erlaube das", "erlaub es", "erlauben", "gib frei", "gib das frei", "freigeben", "allow it", "allow that", "allow",
            "approve it", "approve that", "approve", "autorise", "autorise le", "autorise ça", "accepte", "consenti", "permetti",
            "autorizza", "approva", "permítelo", "permite", "autoriza", "aprueba", "apruébalo",
        ],
        .deny: [
            "lehn ab", "lehne ab", "lehn das ab", "lehne das ab", "ablehnen", "deny", "deny it", "deny that", "reject it", "reject that",
            "reject", "refuse", "refuse le", "refuse ça", "rifiuta", "nega", "recházalo", "rechaza", "deniega",
        ],
        .dismiss: [
            "erledigt", "abhaken", "hak das ab", "hak ab", "dismiss", "dismiss it", "mark it done", "c'est fait", "classer", "fatto",
            "archivia", "hecho", "descártalo", "descarta",
        ],
    ]
    static let attentionFillers: Set<String> = ["bitte", "please", "stp", "svp", "per favore", "por favor", "mal", "ok", "okay"]

    /// Leitstellen-Befehl aus dem ganzen Satz; nil bei allem anderen.
    static func attention(_ text: String) -> Attention? {
        var t = text.lowercased().replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "-", with: " ")
        t = String(t.unicodeScalars.filter { !".,!?¡¿…\"„“”".unicodeScalars.contains($0) }.map(Character.init))
        t = t.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var changed = true
        while changed {
            changed = false
            for f in attentionFillers {
                if t.hasPrefix(f + " ") { t.removeFirst(f.count + 1); changed = true }
                if t.hasSuffix(" " + f) { t.removeLast(f.count + 1); changed = true }
            }
        }
        return attentionPhrases.first { $0.value.contains(t) }?.key
    }

    /// Aufruf für einen Leitstellen-Befehl: Springen und Antworten gelten dem obersten passenden Eintrag (Freigaben und
    /// Fragen zuerst), Abhaken dem obersten erledigten. Nil, wenn keiner passt (dann geht der Satz ans Modell).
    public static func call(_ command: Attention, items: [AttentionItem]) -> ToolCall? {
        func call(_ name: String, _ item: AttentionItem, _ answer: String? = nil) -> ToolCall {
            var args: [String: JSONValue] = ["id": .string(item.id)]
            if let answer { args["answer"] = .string(answer) }
            return ToolCall(id: "quick-attention", name: name, arguments: .object(args))
        }
        switch command {
        case .jump:
            return items.first { !$0.session.isEmpty }.map { call(AttentionTools.jump, $0) }
        case .allow, .deny:
            return items.first { $0.answers.contains(.allow) }.map { call(AttentionTools.answer, $0, command.rawValue) }
        case .dismiss:
            return items.first { !$0.kind.waitsForUser }.map { call(AttentionTools.dismiss, $0) }
        }
    }

    static let verbs: Set<String> = ["öffne", "öffnen", "starte", "open", "launch", "start", "ouvre", "lance", "apri", "avvia", "abre"]
    /// Füllwörter davor und danach.
    static let fillers: Set<String> = ["bitte", "mal", "please", "stp", "svp", "per", "favore", "por", "favor"]
    static let articles: Set<String> = ["den", "die", "das", "the", "le", "la", "les", "il", "lo", "el"]
    static let appWords: Set<String> = ["app", "application", "applicazione", "aplicación", "programm"]
    /// Längster Name in Wörtern; mehr ist ein Satz, kein App-Name.
    static let maxWords = 4

    public static func parse(_ text: String) -> QuickCommand? {
        if let command = attention(text) { return .attention(command) }
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = t.last, ".!…".contains(last) { t.removeLast() }
        var words = t.split(whereSeparator: \.isWhitespace).map(String.init)
        func lower(_ w: String) -> String { w.lowercased() }
        while let first = words.first, fillers.contains(lower(first)) { words.removeFirst() }
        guard let verb = words.first, verbs.contains(lower(verb)) else { return nil }
        words.removeFirst()
        while let last = words.last, fillers.contains(lower(last)) { words.removeLast() }
        while let first = words.first, fillers.contains(lower(first)) { words.removeFirst() }
        // Artikel und „App“ nur, wenn danach noch ein Name kommt; „l’app“/„l'Inventaire“ hängen am Wort.
        if words.count > 1, articles.contains(lower(words[0])) { words.removeFirst() }
        if let first = words.first, let r = first.range(of: #"^[lL][’']"#, options: .regularExpression), first.count > 2 {
            words[0] = String(first[r.upperBound...])
        }
        if words.count > 1, appWords.contains(lower(words[0])) { words.removeFirst() }
        let name = words.joined(separator: " ")
        guard !words.isEmpty, words.count <= maxWords, name.count <= 60, OpenTools.isValidAppName(name), !name.contains("."),
              !name.contains("?"), !(words.count == 1 && (articles.contains(lower(name)) || appWords.contains(lower(name)))) else { return nil }
        return .openApp(name)
    }
}
