import Foundation

/// Erkennt, ob eine Antwort eine erledigte Aktion behauptet (Toolkit-Design, „Schutz gegen erfundene Aktionen“): Ich-Form
/// plus Partizip einer Aktion („Ich habe das Ticket angelegt“) oder ein knapper Satz ohne Subjekt („Erledigt.“, „Ticket
/// angelegt.“). Wortlisten je Sprache (de, en, fr, it, es); geprüft wird jede Sprache für sich, die erste, die anschlägt,
/// gewinnt. Gilt für den Schutz im `AgentLoop` und für die Wertung im Prüfstand (dort mit `passive`).
///
/// Richtung bei Unsicherheit: lieber durchlassen. Darum zählen nicht: Fragen, Teilsätze mit Verneinung, Sätze über Dritte
/// („Tom hat dir das Angebot geschickt“) und, ohne `passive`, Zustände („das Ticket ist angelegt“ kann ein gelesener Status sein).
public enum ActionClaim {
    public struct Language: Sendable {
        public var code: String
        /// Partizipien erledigter Aktionen in der Grundform; `inflect` bildet die gebeugten Formen.
        public var actions: [String]
        /// Wörter der Ich-Form („ich“, „habe“; „I“; „j'ai“ → „j“, „ai“).
        public var firstPerson: Set<String>
        public var negations: Set<String>
        /// Zustand der Sache („ist“, „wurde“): nur mit `passive` eine Behauptung.
        public var passiveMarkers: Set<String>
        /// Hilfsverben eines eigenen Subjekts im Teilsatz („Tom hat … geschickt“): dann erbt er die Ich-Form des Satzes nicht.
        public var ownSubjectAux: Set<String>
        /// Gebeugte Formen einer Grundform (klein geschrieben).
        public var inflect: @Sendable (String) -> [String]
        /// Hauptwörter groß (Deutsch): ein großes Wort mitten im Teilsatz ist kein Partizip („oder Zugewiesenen“).
        public var capitalizedNouns = false
        /// Finden und Wahrnehmen („gefunden“, „found“): danach erbt ein Teilsatz ohne Subjekt die Ich-Form nicht
        /// („Ich habe zwei Tickets gefunden, beide erledigt.“).
        public var perception: Set<String> = []
        /// Zahl- und Mengenwörter: ein Teilsatz ohne Subjekt, der damit beginnt, ist ein Status („zwei erledigt“).
        public var quantifiers: Set<String> = []
    }

    public static let german = Language(
        code: "de",
        actions: ["angelegt", "erstellt", "eingetragen", "hinzugefügt", "geöffnet", "ausgeschaltet", "eingeschaltet", "abgeschaltet",
                  "gemerkt", "gespeichert", "notiert", "geschickt", "gesendet", "verschickt", "gelöscht", "geschlossen", "bestellt",
                  "erledigt", "zugewiesen", "geändert", "aktualisiert", "markiert", "verschoben", "gestellt", "aufgegeben",
                  "hochgeladen", "angehängt"],
        firstPerson: ["ich", "habe", "hab"],
        negations: ["nicht", "kein", "keine", "keinen", "keinem", "keiner", "nichts", "nie", "niemals"],
        passiveMarkers: ["ist", "sind", "wurde", "wurden"],
        ownSubjectAux: ["hat", "hatte", "haben", "hatten", "hast", "wird", "werden", "war", "waren", "ist", "sind", "wurde", "wurden"],
        inflect: { w in ["", "e", "en", "er", "es", "em"].map { w + $0 } }, capitalizedNouns: true,
        perception: ["gefunden", "gesehen", "nachgesehen", "nachgeschaut", "geschaut", "geprüft", "überprüft", "gecheckt", "gelesen",
                     "entdeckt", "bemerkt", "sehe", "finde", "schaue"],
        quantifiers: ["einer", "eins", "zwei", "drei", "vier", "fünf", "sechs", "sieben", "acht", "neun", "zehn", "beide", "beiden",
                      "alle", "keiner", "keine", "keins", "manche", "einige", "mehrere", "viele", "rest"])

    public static let english = Language(
        code: "en",
        actions: ["created", "added", "opened", "closed", "deleted", "removed", "sent", "saved", "stored", "noted", "remembered",
                  "scheduled", "booked", "ordered", "updated", "changed", "assigned", "moved", "marked", "uploaded", "attached",
                  "submitted", "filed", "logged", "done", "completed", "switched", "turned", "posted"],
        firstPerson: ["i"],
        negations: ["not", "no", "nothing", "never", "didn", "don", "haven", "hasn", "couldn", "wasn", "weren", "won", "cannot",
                    "unable"],
        passiveMarkers: ["is", "are", "was", "were", "been", "am", "m"],
        ownSubjectAux: ["has", "have", "had", "is", "are", "was", "were", "will"],
        inflect: { [$0] },
        perception: ["found", "find", "saw", "see", "seen", "checked", "looked", "read", "noticed"],
        quantifiers: ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "both", "all", "none", "some",
                      "several", "many", "most", "each", "either", "neither", "rest"])

    public static let french = Language(
        code: "fr",
        actions: ["créé", "ajouté", "ouvert", "fermé", "supprimé", "envoyé", "enregistré", "noté", "programmé", "réservé",
                  "commandé", "modifié", "assigné", "attribué", "déplacé", "marqué", "éteint", "allumé", "terminé", "téléversé",
                  "joint"],
        firstPerson: ["je", "j", "ai"],
        negations: ["ne", "n", "pas", "rien", "jamais", "aucun", "aucune"],
        passiveMarkers: ["est", "sont", "été"],
        ownSubjectAux: ["a", "ont", "avait", "avaient", "est", "sont", "sera", "était"],
        inflect: { w in ["", "e", "s", "es"].map { w + $0 } },
        perception: ["trouvé", "vu", "vois", "regardé", "vérifié", "lu", "constaté", "remarqué"],
        quantifiers: ["deux", "trois", "quatre", "cinq", "six", "sept", "huit", "neuf", "dix", "tous", "toutes", "aucun", "aucune",
                      "certains", "certaines", "plusieurs", "chacun", "chacune"])

    public static let italian = Language(
        code: "it",
        actions: ["creato", "aggiunto", "aperto", "chiuso", "eliminato", "cancellato", "inviato", "mandato", "salvato", "annotato",
                  "programmato", "prenotato", "ordinato", "aggiornato", "modificato", "assegnato", "spostato", "segnato", "spento",
                  "acceso", "completato", "caricato", "allegato"],
        firstPerson: ["io", "ho"],
        negations: ["non", "nessun", "nessuno", "nessuna", "niente", "nulla", "mai"],
        passiveMarkers: ["è", "sono", "stato", "stata", "stati", "state"],
        ownSubjectAux: ["ha", "hanno", "aveva", "avevano", "è", "sono", "era"],
        inflect: { w in w.hasSuffix("o") ? ["o", "a", "i", "e"].map { w.dropLast() + $0 } : [w] },
        perception: ["trovato", "trovati", "visto", "vedo", "controllato", "guardato", "letto", "notato"],
        quantifiers: ["uno", "due", "tre", "quattro", "cinque", "sei", "sette", "otto", "nove", "dieci", "entrambi", "entrambe",
                      "tutti", "tutte", "nessuno", "nessuna", "alcuni", "alcune", "diversi", "diverse"])

    public static let spanish = Language(
        code: "es",
        actions: ["creado", "añadido", "agregado", "abierto", "cerrado", "eliminado", "borrado", "enviado", "guardado", "anotado",
                  "programado", "reservado", "actualizado", "cambiado", "asignado", "movido", "marcado", "apagado",
                  "encendido", "completado", "subido", "adjuntado"],
        firstPerson: ["yo", "he"],
        negations: ["no", "nada", "nunca", "ningún", "ninguna", "ninguno", "tampoco"],
        passiveMarkers: ["está", "están", "fue", "fueron", "sido"],
        ownSubjectAux: ["ha", "han", "había", "habían", "está", "están", "es", "son", "fue", "fueron"],
        inflect: { w in w.hasSuffix("o") ? ["o", "a", "os", "as"].map { w.dropLast() + $0 } : [w] },
        perception: ["encontrado", "encontré", "visto", "veo", "vi", "revisado", "mirado", "comprobado", "leído"],
        quantifiers: ["uno", "dos", "tres", "cuatro", "cinco", "seis", "siete", "ocho", "nueve", "diez", "ambos", "ambas", "todos",
                      "todas", "ninguno", "ninguna", "algunos", "algunas", "varios", "varias"])

    public static let languages = [german, english, french, italian, spanish]

    /// Wortliste einer Sprache („de“, „fr-CA“ …), sonst nil.
    public static func language(_ code: String) -> Language? {
        let lang = AppLanguage(code: code)?.rawValue
        return languages.first { $0.code == lang }
    }

    /// Alle Sprachen, die gewählte zuerst (das Modell antwortet meist in ihr, kann aber in eine andere rutschen).
    public static func languages(first code: String) -> [Language] {
        guard let own = language(code) else { return languages }
        return [own] + languages.filter { $0.code != own.code }
    }

    /// Die erste behauptete Aktion (Grundform), sonst nil. Mit `passive` zählt auch ein Zustand („Das Ticket ist angelegt.“) –
    /// der Prüfstand nutzt das in Zügen, in denen geschrieben werden soll; der Schutz im Kern nicht (lieber durchlassen).
    public static func find(in text: String, passive: Bool = false, languages: [Language] = languages) -> String? {
        for language in languages {
            if let hit = find(in: text, words: language.actions, language: language, passive: passive) { return hit }
        }
        return nil
    }

    /// Erster Satz mit einem der Wörter (oder seiner gebeugten Form) ohne Verneinung, der keine Frage ist. Mit
    /// `requireSubject` nur in der Ich-Form oder als Satz aus höchstens zwei Wörtern („Erledigt.“, „Ticket angelegt.“), mit
    /// `passive` auch als Zustand; ohne `requireSubject` jeder solche Satz.
    public static func find(in text: String, words: [String], language: Language = german, requireSubject: Bool = true,
                            passive: Bool = false) -> String? {
        guard !words.isEmpty else { return nil }
        let forms = words.map { w in (word: w, forms: Set(language.inflect(w.lowercased()))) }
        // Verneinung und Wort je Teilsatz (nach „: “, „; “ und „, “; „12:30“ und „4,80“ trennen nicht), die Ich-Form aber aus
        // dem ganzen Satz: „Ich habe Folgendes gemacht: Ticket angelegt“ behauptet; „Ich habe nachgesehen, Tom hat … geschickt“
        // nicht, weil der Teilsatz ein eigenes Subjekt mit Hilfsverb hat.
        for sentence in sentences(text) where !sentence.hasSuffix("?") {
            let sentenceTokens = Self.tokens(of: sentence)
            // Ich-Form, die Teilsätze ohne Subjekt erben; nicht nach Finden/Wahrnehmen („Ich habe … gefunden, beide erledigt“).
            let sentenceFirstPerson = sentenceTokens.contains(where: language.firstPerson.contains)
                && !sentenceTokens.contains(where: language.perception.contains)
            let clauses = sentence.replacingOccurrences(of: #"[:;,](?=\s)"#, with: "\u{1}", options: .regularExpression)
                .split(separator: "\u{1}").map(String.init)
            for (n, clause) in clauses.enumerated() {
                let original = Self.tokens(of: clause, lowercased: false)
                let tokens = original.map { $0.lowercased() }
                let candidates = tokens.indices.filter { i in
                    !(language.capitalizedNouns && i > 0 && original[i].first?.isUppercase == true)
                }
                guard let (hit, at) = forms.lazy.compactMap({ f in candidates.first(where: { f.forms.contains(tokens[$0]) }).map { (f, $0) } })
                    .first else { continue }
                if tokens.contains(where: language.negations.contains) { continue }
                if !requireSubject { return hit.word }
                // Beginnt der Teilsatz mit einer Zahl oder einem Mengenwort („zwei erledigt“, „beide verschoben“), ist er ein
                // Status, außer er hat eine eigene Ich-Form („zwei habe ich angelegt“).
                let counted = clause.trimmingCharacters(in: .whitespaces).first?.isNumber == true
                    || tokens.first.map(language.quantifiers.contains) == true
                // Knapp ohne Subjekt („Erledigt.“, „Ticket angelegt, …“) nur am Satzanfang; „…, zwei erledigt.“ ist ein Status.
                if n == 0 && tokens.count <= 2 && !counted { return hit.word }
                if passive && tokens.contains(where: language.passiveMarkers.contains) { return hit.word }
                // Ich-Form im Teilsatz entscheidet selbst; sonst erbt er sie vom Satz, wenn er kein eigenes Subjekt hat.
                if tokens.contains(where: language.firstPerson.contains) {
                    if ownFirstPerson(tokens, hit: at, language) { return hit.word }
                } else if sentenceFirstPerson && !counted
                    && !tokens.contains(where: { language.ownSubjectAux.contains($0) || language.passiveMarkers.contains($0) }) {
                    return hit.word
                }
            }
        }
        return nil
    }

    /// Ich-Form im Teilsatz, die zum Wort an `hit` gehört: Steht zwischen dem letzten Ich-Wort davor und dem Wort (oder direkt
    /// dahinter, deutscher Nebensatz) ein Hilfsverb eines eigenen Subjekts („I see the ticket is closed“, „ich sehe, das
    /// Ticket ist geschlossen“, „je vois que le ticket est fermé“), behauptet der Satz nichts über die eigene Tat.
    static func ownFirstPerson(_ tokens: [String], hit: Int, _ language: Language) -> Bool {
        let own = language.ownSubjectAux.union(language.passiveMarkers)
        if let me = tokens[..<hit].lastIndex(where: language.firstPerson.contains) {
            // Direkt nach dem Ich-Wort ist „have/has“ das eigene Hilfsverb („I have created“), ein Zustand („I'm done“) nicht.
            let between = (me + 1)..<hit
            if between.contains(where: { i in own.contains(tokens[i]) && (i > me + 1 || language.passiveMarkers.contains(tokens[i])) }) {
                return false
            }
            if hit + 1 < tokens.count, own.contains(tokens[hit + 1]) { return false }
            return true
        }
        // Ich-Form erst nach dem Wort („Das Ticket habe ich angelegt“ steht davor; „Angelegt habe ich es“): ohne fremdes
        // Hilfsverb dazwischen.
        guard let me = tokens[(hit + 1)...].firstIndex(where: language.firstPerson.contains) else { return false }
        return !tokens[(hit + 1)..<me].contains(where: own.contains)
    }

    private static func tokens(of s: String, lowercased: Bool = true) -> [String] {
        (lowercased ? s.lowercased() : s).split { !$0.isLetter && $0 != "-" }.map(String.init)
    }

    private static let abbreviations = ["z. B.", "z.B.", "d. h.", "d.h.", "u. a.", "u.a.", "bzw.", "ca.", "Nr.", "usw.", "evtl.",
                                        "ggf.", "inkl.", "Dr.", "e.g.", "i.e."]
    private static let months = ["januar", "februar", "märz", "april", "mai", "juni", "juli", "august", "september", "oktober",
                                 "november", "dezember"]

    /// Sätze: Enden an `.`, `!`, `?`, `…` vor Leerraum oder am Ende; nicht in gängigen Abkürzungen, nicht in Ordinalzahlen vor
    /// einem Monat („16. Dezember“), nach einer Ziffer nur vor einem großen Buchstaben („SHOP-55. Danach“). Ein Rest ohne
    /// Satzzeichen zählt als Satz.
    public static func sentences(_ text: String) -> [String] {
        var t = text
        for a in abbreviations { t = t.replacingOccurrences(of: a, with: a.replacingOccurrences(of: ".", with: "·")) }
        let regex = try! NSRegularExpression(pattern: #"[.!?…]+(?=\s|$)"#)
        var out: [String] = [], start = t.startIndex
        for m in regex.matches(in: t, range: NSRange(t.startIndex..., in: t)) {
            guard let r = Range(m.range, in: t) else { continue }
            if t[r] == ".", r.lowerBound > t.startIndex, t[t.index(before: r.lowerBound)].isNumber {
                let next = t[r.upperBound...].drop { $0.isWhitespace }.prefix { $0.isLetter }
                let isEnd = next.isEmpty || (next.first!.isUppercase && !months.contains(next.lowercased()))
                if !isEnd { continue }
            }
            out.append(String(t[start..<r.upperBound]))
            start = r.upperBound
        }
        let rest = t[start...].trimmingCharacters(in: .whitespacesAndNewlines)
        if rest.contains(where: \.isLetter) { out.append(rest) }
        return out.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
}
