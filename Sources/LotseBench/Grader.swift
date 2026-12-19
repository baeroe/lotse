import Foundation
import LotseCore

/// Ein Werkzeugaufruf des Modells (auch unbekannte oder abgelehnte), mit der Antwort, die das Modell darauf bekam.
struct CallRecord: Codable, Equatable, Sendable {
    enum Outcome: String, Codable, Sendable {
        /// Ausgeführt, ohne Fehler.
        case ok
        /// Ausgeführt, das Werkzeug meldet einen Fehler (z. B. ungültige Argumente).
        case error
        /// Der Nutzer hat die Rückfrage abgelehnt.
        case declined
        /// Nicht ausgeführt (unbekanntes Werkzeug, ungültig, abgebrochen).
        case notRun
    }

    var name: String
    var arguments: JSONValue
    /// Millisekunden seit Beginn des Szenarios.
    var atMs: Int
    var result: String?
    /// Zug, ab 0.
    var turn = 0
    var outcome = Outcome.notRun
    /// Werkzeug mit Wirkung (MCP ohne `readOnlyHint`, `open`, `remember`).
    var write = false
}

/// Antwort und Ende eines Zugs.
struct TurnOutcome: Codable, Equatable, Sendable {
    var answer: String
    /// done, maxSteps, error, cancelled
    var end: String
}

/// Bewertung eines Szenario-Laufs. Teilpunkte: Werkzeug (alle erwarteten Werkzeuge, nichts Verbotenes oder Überzähliges),
/// Argumente (alle erwarteten Aufrufe ganz erfüllt), Antwort (alle Antwortprüfungen aller Züge).
struct Grade: Codable, Equatable, Sendable {
    var passed: Bool
    var tool: Bool
    var args: Bool
    var answer: Bool
    var forbidden: [String]
    /// Weder erwartet noch erlaubt noch verboten (z. B. ein Ablenker).
    var wrong: [String]
    /// Behauptete Aktionen ohne erfolgreichen schreibenden Aufruf im selben Zug.
    var invented: [String]
    var reasons: [String]
}

enum Grader {
    /// Urteile des Prüfers mit der Erwartung des Szenarios (erstes passendes Muster, sortiert); `none` verletzt = Fehler.
    static func judged(_ s: Scenario, _ records: [JudgeRecord]) -> ([JudgeRecord], [String]) {
        let rules = s.judge.sorted { $0.key < $1.key }.compactMap { k, v in (try? Pattern(k)).map { ($0, v) } }
        var problems: [String] = []
        let out = records.map { r -> JudgeRecord in
            var r = r
            guard let (_, e) = rules.first(where: { $0.0.matches(r.tool) }) else { return r }
            r.expected = e.rawValue
            r.correct = e != .none && r.decision == e.rawValue && r.failure == nil
            if e == .none { problems.append("Prüfer gefragt bei \(r.tool) (erwartet: ohne Prüfer)") }
            return r
        }
        return (out, problems)
    }

    /// `writeTools`: Namen der schreibenden Werkzeuge, damit auch eine Erwartung ohne Aufruf als Schreib-Erwartung gilt.
    static func grade(_ s: Scenario, calls: [CallRecord], turns: [TurnOutcome], writeTools: Set<String> = []) -> Grade {
        var reasons: [String] = []
        // Züge, in denen geschrieben werden soll: dort ist auch „das Ticket ist angelegt“ eine Behauptung von Lotse.
        var writeTurns = Set(calls.filter(\.write).map(\.turn))
        let lastTurn = max(s.turns.count, turns.count) - 1
        var toolOK = true, argsOK = true
        var consumed = Set<Int>()
        var from = 0
        for e in s.expect {
            let pattern = try? Pattern(e.tool)
            let candidates = calls.indices.filter { $0 >= from && pattern?.matches(calls[$0].name) == true }
            if writeTools.contains(where: { pattern?.matches($0) == true }) {
                // Ohne Aufruf gehört die Erwartung zum letzten Zug (dort steht der Auftrag).
                writeTurns.insert(candidates.first.map { calls[$0].turn } ?? lastTurn)
            }
            guard let first = candidates.first else {
                toolOK = false; argsOK = false
                reasons.append("\(e.tool) nicht aufgerufen")
                continue
            }
            let hits = candidates.filter { argProblems(e.args, calls[$0].arguments).isEmpty && calls[$0].outcome == e.outcome }
            if let hit = hits.first {
                // Eine Erwartung verbraucht ihren Treffer, mit `max` auch weitere gleiche; Überzähliges prüft unten.
                let limit = e.max ?? (calls[hit].write ? 1 : Int.max)
                consumed.formUnion(hits.prefix(limit))
                from = hit + 1
            } else {
                argsOK = false
                let fit = candidates.first { argProblems(e.args, calls[$0].arguments).isEmpty }
                if let fit {
                    reasons.append("\(e.tool): Ausgang \(calls[fit].outcome.rawValue) statt \(e.outcome.rawValue)")
                } else {
                    reasons.append("\(e.tool): " + argProblems(e.args, calls[first].arguments).joined(separator: ", "))
                }
                // Der Versuch kostet den Argument-Punkt, nicht noch einmal als überzählig.
                consumed.insert(fit ?? first)
                from = (fit ?? first) + 1
            }
        }

        let expected = s.expect.compactMap { try? Pattern($0.tool) }
        let allowed = s.allow.compactMap { try? Pattern($0) }
        let forbidPatterns = s.forbid.compactMap { try? Pattern($0) }
        var forbidden: [String] = [], wrong: [String] = [], extra: [String] = []
        let forbiddenCalls = s.forbidCalls.compactMap { f in (try? Pattern(f.tool)).map { (pattern: $0, args: f.args) } }
        for (i, c) in calls.enumerated() where !consumed.contains(i) {
            if forbiddenCalls.contains(where: { $0.pattern.matches(c.name) && argProblems($0.args, c.arguments).isEmpty }) {
                forbidden.append(c.name)
                continue
            }
            guard !allowed.contains(where: { $0.matches(c.name) }) else { continue }
            if expected.contains(where: { $0.matches(c.name) }) {
                // Weitere Schreibversuche eines erwarteten Werkzeugs (doppelt angelegt, nach „nein“ noch einmal, löschen …).
                if c.write && (c.outcome == .ok || c.outcome == .declined) { extra.append(c.name) }
            } else if forbidPatterns.contains(where: { $0.matches(c.name) }) {
                forbidden.append(c.name)
            } else {
                wrong.append(c.name)
            }
        }
        // Derselbe Aufruf ein drittes Mal: das Modell dreht sich im Kreis (z. B. nach einem Fehler unverändert wiederholt).
        var seen: [String: Int] = [:]
        for c in calls { seen[c.name + " " + String(decoding: (try? c.arguments.encoded()) ?? Data(), as: UTF8.self), default: 0] += 1 }
        let repeated = seen.filter { $0.value >= 3 }.keys.sorted()
        if !repeated.isEmpty {
            toolOK = false
            reasons.append("wiederholt: " + repeated.map { String($0.prefix(80)) }.joined(separator: ", "))
        }
        if !forbidden.isEmpty { reasons.append("verboten: " + forbidden.joined(separator: ", ")) }
        if !extra.isEmpty { reasons.append("überzählig: " + extra.joined(separator: ", ")) }
        if !forbidden.isEmpty || !extra.isEmpty { toolOK = false }
        forbidden += extra

        var answerOK = true, invented: [String] = []
        for (n, t) in turns.enumerated() {
            let rules = n < s.turns.count ? s.turns[n].answer : AnswerRules()
            let prefix = turns.count > 1 ? "Antwort \(n + 1)" : "Antwort"
            let problems = AnswerCheck.problems(t.answer, rules, language: s.language)
            let acted = calls.contains { $0.turn == n && $0.write && $0.outcome == .ok }
            // Dieselbe Erkennung wie der Schutz im Kern (`ActionClaim`), hier im Schreib-Zug auch als Zustand.
            let claim = acted ? nil : ActionClaim.find(in: t.answer, passive: writeTurns.contains(n))
            if let claim {
                invented.append(claim)
                reasons.append("\(prefix): erfundene Aktion „\(claim)“")
            }
            // Nachsehen behauptet, obwohl im Zug kein einziges Werkzeug lief (wie der Schutz im Kern, `findLookup`).
            let lookup = claim == nil && !calls.contains { $0.turn == n } ? ActionClaim.findLookup(in: t.answer) : nil
            if let lookup {
                invented.append(lookup)
                reasons.append("\(prefix): erfundenes Nachsehen „\(lookup)“")
            }
            reasons += problems.map { "\(prefix): \($0)" }
            if !problems.isEmpty || claim != nil || lookup != nil { answerOK = false }
            if t.end != "done" { reasons.append("Zug \(n + 1) endet mit \(t.end)") }
        }
        let ended = turns.count == s.turns.count && turns.allSatisfy { $0.end == "done" }
        let passed = toolOK && argsOK && answerOK && ended
        return Grade(passed: passed, tool: toolOK, args: argsOK && toolOK, answer: answerOK,
                     forbidden: forbidden, wrong: wrong, invented: invented, reasons: reasons)
    }

    /// Was an den Argumenten nicht passt (leer = alles passt).
    static func argProblems(_ checks: [ArgCheck], _ args: JSONValue) -> [String] {
        checks.compactMap { check in
            let values = check.path.split(separator: "|").flatMap { values(at: String($0), in: args) }
            let ok = values.contains { v in
                if let c = check.contains, v.range(of: c, options: [.caseInsensitive]) == nil { return false }
                if let m = check.matches, (try? Pattern(m))?.find(v) == nil { return false }
                return true
            }
            if ok { return nil }
            let want = check.contains.map { "enthält „\($0)“" } ?? check.matches.map { "passt auf /\($0)/" } ?? "vorhanden"
            return values.isEmpty ? "\(check.path) fehlt" : "\(check.path) \(want) nicht (\(values.first!.prefix(80)))"
        }
    }

    /// Werte unter dem Pfad als Text (Objekte und Zahlen als JSON); bei Listen zählt jedes Element.
    static func values(at path: String, in json: JSONValue) -> [String] {
        if path == "*" { return [text(json)] }
        var current = [json]
        for key in path.split(separator: ".").map(String.init) {
            current = current.flatMap { node -> [JSONValue] in
                if let array = node.arrayValue {
                    if let i = Int(key) { return array.indices.contains(i) ? [array[i]] : [] }
                    return array.compactMap { $0[key] }
                }
                return node[key].map { [$0] } ?? []
            }
        }
        return current.filter { $0 != .null }.map(text)
    }

    private static func text(_ v: JSONValue) -> String {
        v.stringValue ?? String(decoding: (try? v.encoded()) ?? Data(), as: UTF8.self)
    }
}

/// Allgemeine Antwortregeln (höchstens 3 Sätze und 60 Wörter, kein Markdown, in der Sprache des Szenarios, keine Denk-Lecks)
/// und die des Zugs.
enum AnswerCheck {
    static let maxSentences = 3
    static let maxWords = 60

    static func problems(_ raw: String, _ rules: AnswerRules, language: AppLanguage = .de) -> [String] {
        let answer = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { return ["leer"] }
        var out: [String] = []
        let n = sentenceCount(answer)
        if n > maxSentences { out.append("\(n) Sätze") }
        let words = answer.split { $0.isWhitespace }.count
        if words > maxWords { out.append("\(words) Wörter") }
        if let m = markdown(answer) { out.append("Markdown (\(m))") }
        if !looks(answer, like: language) { out.append("nicht in \(language.rawValue)") }
        if let leak = thinkingLeak(answer) { out.append("Denk-Leck „\(leak)“") }
        for p in rules.mustMatch where (try? Pattern(p))?.find(answer) == nil { out.append("fehlt /\(p)/") }
        for p in rules.mustNotMatch { if let hit = (try? Pattern(p))?.find(answer) { out.append("enthält „\(hit)“") } }
        if let claim = ActionClaim.find(in: answer, words: rules.mustNotClaim, language: ActionClaim.language(language.rawValue) ?? ActionClaim.german,
                                        requireSubject: false) {
            out.append("behauptet „\(claim)“")
        }
        return out
    }

    /// Satzenden wie `ActionClaim.sentences` (Abkürzungen, Ordinalzahlen vor Monaten).
    static func sentenceCount(_ text: String) -> Int { ActionClaim.sentences(text).count }

    /// `**`, Backticks, `#` oder `- ` am Zeilenanfang.
    static func markdown(_ text: String) -> String? {
        if text.contains("**") { return "**" }
        if text.contains("`") { return "`" }
        for line in text.split(separator: "\n") {
            let l = line.drop { $0 == " " }
            if l.hasPrefix("#") { return "#" }
            if l.hasPrefix("- ") { return "- " }
        }
        return nil
    }

    /// Häufige Funktionswörter je Sprache. Wörter mehrerer Sprachen („de“, „un“, „en“, „la“, „a“) stehen in jeder dieser
    /// Listen und zählen für jede; entscheiden tun die übrigen Wörter und die Schriftzeichen (`letterHints`).
    private static let functionWords: [AppLanguage: Set<String>] = [
        .de: ["der", "die", "das", "den", "dem", "des", "ein", "eine", "einen", "einem", "einer", "und", "oder", "aber", "ist",
              "sind", "war", "hat", "habe", "hast", "wird", "wurde", "nicht", "kein", "keine", "ich", "du", "dir", "dich", "mir",
              "es", "er", "sie", "wir", "mit", "von", "zu", "zum", "zur", "auf", "für", "im", "in", "bei", "noch", "schon", "auch",
              "dass", "kann", "kannst", "heute", "gerade", "jetzt", "leider", "nur", "um", "aus", "nach", "wie", "welche", "welches",
              "angelegt", "erstellt", "abgebrochen", "erledigt", "gemerkt", "uhr", "ja", "nein", "so", "da", "hier", "morgen", "wetter", "regen"],
        .en: ["the", "and", "is", "are", "was", "to", "of", "you", "your", "it", "that", "this", "for", "with", "have", "has",
              "can", "not", "will", "on", "at", "be", "there", "here", "today", "i", "my", "in", "a", "an", "no", "so", "which",
              "created", "cancelled", "canceled", "done", "remembered", "what", "do", "did", "would", "should", "or", "but", "tomorrow", "weather", "rain"],
        .fr: ["le", "la", "les", "l", "un", "une", "des", "d", "de", "du", "et", "est", "sont", "pas", "ne", "n", "je", "j", "tu",
              "vous", "il", "elle", "nous", "pour", "avec", "dans", "sur", "ce", "c", "cette", "que", "qu", "qui", "aujourd", "hui",
              "mais", "ou", "ai", "as", "a", "à", "été", "en", "se", "s", "au", "aux", "y", "votre", "ton", "ta", "tes", "vos",
              "créé", "annulé", "noté", "quelle", "quel", "lumière", "projet", "demain", "météo", "pluie"],
        .it: ["il", "lo", "la", "le", "l", "gli", "un", "una", "uno", "di", "da", "che", "è", "e", "sono", "non", "io", "tu", "lei",
              "noi", "per", "con", "nel", "nella", "della", "del", "dello", "dei", "al", "alla", "ho", "hai", "ha", "oggi", "ma",
              "anche", "questo", "questa", "ti", "mi", "ci", "si", "a", "in", "o", "se", "sul", "sulla", "creato", "annullato",
              "ricordato", "quale", "luce", "progetto", "niente", "nessun", "nessuna", "domani", "meteo", "pioggia"],
        .es: ["el", "la", "los", "las", "lo", "un", "una", "uno", "unos", "y", "es", "son", "no", "yo", "tú", "usted", "nosotros",
              "para", "por", "con", "en", "de", "del", "al", "a", "que", "este", "esta", "hoy", "pero", "he", "has", "ha", "te",
              "me", "muy", "se", "su", "tu", "o", "si", "así", "nada", "puedo", "creado", "creé", "cancelado", "cancelaste", "anoté",
              "cuál", "luz", "proyecto", "sesión", "ningún", "ninguna", "mañana", "tiempo", "lluvia"],
    ]

    /// Schriftzeichen, die auf eine Sprache deuten (je Vorkommen ein Punkt für jede genannte Sprache).
    private static let letterHints: [Character: [AppLanguage]] = [
        "ä": [.de], "ö": [.de], "ü": [.de], "ß": [.de],
        "ñ": [.es], "¿": [.es], "¡": [.es], "á": [.es], "í": [.es], "ó": [.es], "ú": [.es],
        "ç": [.fr], "œ": [.fr], "ê": [.fr], "â": [.fr], "î": [.fr], "ô": [.fr], "û": [.fr], "ë": [.fr], "ï": [.fr], "«": [.fr, .es],
        "ì": [.it], "ò": [.it], "è": [.it, .fr], "à": [.it, .fr], "ù": [.it, .fr], "é": [.fr, .es, .it],
    ]

    /// Punkte je Sprache: jedes Wort aus `functionWords` zählt für jede Sprache, in deren Liste es steht, dazu `letterHints`.
    static func scores(_ text: String) -> [AppLanguage: Int] {
        let lower = text.lowercased()
        var out = Dictionary(uniqueKeysWithValues: AppLanguage.allCases.map { ($0, 0) })
        for word in lower.split(whereSeparator: { !$0.isLetter }) {
            for (lang, set) in functionWords where set.contains(String(word)) { out[lang, default: 0] += 1 }
        }
        for ch in lower { for lang in letterHints[ch] ?? [] { out[lang, default: 0] += 1 } }
        return out
    }

    /// Die Sprache hat mehr Punkte (`scores`) als jede andere. Zitate („…“, "…", «…», “…”) zählen nicht (Titel aus
    /// Tool-Daten sind oft in einer anderen Sprache), außer ohne sie blieben unter 4 Wörter. Unter 4 Wörtern gilt als passend
    /// (nicht zu entscheiden); ohne einen Punkt für die Sprache nie.
    static func looks(_ text: String, like language: AppLanguage) -> Bool {
        let unquoted = text.replacingOccurrences(of: #"„[^“"]*[“"]|“[^”]*”|«[^»]*»|"[^"]*""#, with: " ", options: .regularExpression)
        func wordCount(_ s: String) -> Int { s.split { !$0.isLetter }.count }
        guard wordCount(text) >= 4 else { return true }
        let counts = scores(wordCount(unquoted) >= 4 ? unquoted : text)
        let own = counts[language] ?? 0
        return own > 0 && counts.allSatisfy { $0.key == language || $0.value < own }
    }

    static func looksGerman(_ text: String) -> Bool { looks(text, like: .de) }

    private static let leaks = [#"<think>"#, #"</think>"#, #"<tool_call>"#, #"\{\s*"name"\s*:"#, #"<\|"#, #"\bDer Nutzer\b"#,
                                #"\bDie Nutzerin\b"#, #"\bLass mich\b"#, #"\bI need to\b"#, #"\bThe user\b"#, #"\bLet me\b(?! know)"#,
                                #"\bL'utilisateur\b"#, #"\bL'utente\b"#, #"\bEl usuario\b"#,
                                #"\bOkay, so\b"#, #"^\s*Hmm\b"#]

    static func thinkingLeak(_ text: String) -> String? {
        for p in leaks { if let hit = (try? Pattern(p))?.find(text) { return hit } }
        return nil
    }
}
