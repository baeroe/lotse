import Foundation

/// Wertung für den Prüfstand der Spracherkennung (`make stt-bench`, docs/voice.md): Normalisierung, Wortfehlerrate, Fachbegriffe.
public enum STTScore {
    /// Wörter zum Vergleichen: Kompatibilitäts-Normalform, klein, `ß` → `ss`, Satzzeichen weg, Buchstaben und Ziffern getrennt
    /// (`SHOP-59` → `shop 59`), Apostroph in Wörtern fällt weg (`gibt's` → `gibts`), Tausenderpunkt fällt weg (`1.000` → `1000`),
    /// Zahlwörter werden Ziffern (`neunundfünfzig` → `59`, `twenty one` → `21`), `%`/`prozent`/`percent` → `%`.
    public static func tokens(_ text: String) -> [String] {
        let s = text.precomposedStringWithCompatibilityMapping.lowercased().replacingOccurrences(of: "ß", with: "ss")
        let chars = Array(s)
        var raw: [String] = []
        var current = "", kind = 0 // 0 nichts, 1 Buchstaben, 2 Ziffern
        func flush() { if !current.isEmpty { raw.append(current) }; current = ""; kind = 0 }
        var i = 0
        while i < chars.count {
            let c = chars[i]
            let k = c.isLetter ? 1 : (c.isWholeNumber ? 2 : (c.unicodeScalars.allSatisfy { CharacterSet.nonBaseCharacters.contains($0) } ? kind : 0))
            if k == 0 {
                // Apostroph zwischen Buchstaben: Wort läuft weiter. Punkt zwischen Ziffern vor genau drei Ziffern: Tausender.
                let next = i + 1 < chars.count ? chars[i + 1] : " "
                if kind == 1, "'’`".contains(c), next.isLetter { i += 1; continue }
                if kind == 2, c == ".", digitsAhead(chars, from: i + 1) == 3 { i += 1; continue }
                flush()
                if c == "%" { raw.append("%") }
            } else {
                if k != kind { flush() }
                kind = k
                current.append(c)
            }
            i += 1
        }
        flush()
        return mergeNumbers(raw.map { t in
            if t == "prozent" || t == "percent" { return "%" }
            if t.first?.isWholeNumber == true { return String(Int(t).map(String.init) ?? t) } // führende Nullen weg
            return germanNumber(t).map(String.init) ?? t
        })
    }

    /// Fehler (Ersetzen, Auslassen, Einfügen) zwischen Soll- und erkannten Wörtern (Levenshtein über Wörter).
    public static func errors(expected: [String], heard: [String]) -> Int {
        guard !expected.isEmpty else { return heard.count }
        guard !heard.isEmpty else { return expected.count }
        var previous = Array(0...heard.count)
        for (i, e) in expected.enumerated() {
            var row = [i + 1]
            row.reserveCapacity(heard.count + 1)
            for (j, h) in heard.enumerated() {
                row.append(min(previous[j + 1] + 1, row[j] + 1, previous[j] + (e == h ? 0 : 1)))
            }
            previous = row
        }
        return previous[heard.count]
    }

    /// Wortfehlerrate eines Satzes (0 = alles richtig; kann über 1 liegen, wenn viel eingefügt wurde).
    public static func wer(expected: String, heard: String) -> Double {
        let e = tokens(expected)
        return e.isEmpty ? 0 : Double(errors(expected: e, heard: tokens(heard))) / Double(e.count)
    }

    /// Begriffe aus `terms`, die im Sollsatz vorkommen (normalisiert, als ganze Wortfolge), ohne Doppelte.
    public static func terms(_ terms: [String], in expected: String) -> [String] {
        let words = tokens(expected)
        var seen = Set<[String]>()
        return terms.filter { term in
            let t = tokens(term)
            return !t.isEmpty && contains(words, t) && seen.insert(t).inserted
        }
    }

    /// Kommt `term` (normalisiert) als ganze Wortfolge im erkannten Text vor?
    public static func hit(_ term: String, in heard: String) -> Bool {
        let t = tokens(term)
        return !t.isEmpty && contains(tokens(heard), t)
    }

    static func contains(_ words: [String], _ part: [String]) -> Bool {
        guard part.count <= words.count else { return false }
        return (0...(words.count - part.count)).contains { Array(words[$0..<($0 + part.count)]) == part }
    }

    private static func digitsAhead(_ chars: [Character], from start: Int) -> Int {
        var n = 0
        while start + n < chars.count, chars[start + n].isWholeNumber { n += 1 }
        return n
    }

    // MARK: Zahlwörter

    private static let germanUnits: [String: Int] = [
        "ein": 1, "eins": 1, "zwei": 2, "zwo": 2, "drei": 3, "vier": 4, "fünf": 5, "sechs": 6, "sieben": 7, "acht": 8, "neun": 9,
    ]
    private static let germanTeens: [String: Int] = [
        "zehn": 10, "elf": 11, "zwölf": 12, "dreizehn": 13, "vierzehn": 14, "fünfzehn": 15, "sechzehn": 16, "siebzehn": 17,
        "achtzehn": 18, "neunzehn": 19,
    ]
    private static let germanTens: [String: Int] = [
        "zwanzig": 20, "dreissig": 30, "vierzig": 40, "fünfzig": 50, "sechzig": 60, "siebzig": 70, "achtzig": 80, "neunzig": 90,
    ]

    /// Ein deutsches Zahlwort bis 999 999 (`null`, `eins`, `zwölf`, `neunundfünfzig`, `zweihundertdrei`); `ein`/`eine` allein
    /// sind Artikel und bleiben Wörter.
    static func germanNumber(_ word: String) -> Int? {
        if word == "null" { return 0 }
        if word == "ein" { return nil }
        if let t = word.range(of: "tausend") {
            let head = String(word[..<t.lowerBound]), tail = String(word[t.upperBound...])
            let factor = head.isEmpty ? 1 : (head == "ein" ? 1 : below1000(head))
            let rest = tail.isEmpty ? 0 : below1000(tail.hasPrefix("und") ? String(tail.dropFirst(3)) : tail)
            guard let factor, let rest else { return nil }
            return factor * 1000 + rest
        }
        return below1000(word)
    }

    private static func below1000(_ word: String) -> Int? {
        if let h = word.range(of: "hundert") {
            let head = String(word[..<h.lowerBound]), tail = String(word[h.upperBound...])
            let factor = head.isEmpty ? 1 : germanUnits[head]
            let rest = tail.isEmpty ? 0 : below100(tail.hasPrefix("und") ? String(tail.dropFirst(3)) : tail)
            guard let factor, let rest else { return nil }
            return factor * 100 + rest
        }
        return below100(word)
    }

    private static func below100(_ word: String) -> Int? {
        if word != "ein", let u = germanUnits[word] { return u }
        if let t = germanTeens[word] ?? germanTens[word] { return t }
        guard let und = word.range(of: "und") else { return nil }
        guard let u = germanUnits[String(word[..<und.lowerBound])], let t = germanTens[String(word[und.upperBound...])] else { return nil }
        return t + u
    }

    private static let englishUnits: [String: Int] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18,
        "nineteen": 19,
    ]
    private static let englishTens: [String: Int] = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
    ]

    /// Englische Zahlwörter werden Ziffern, Zehner mit folgender Einerstelle eine Zahl (`twenty one` → `21`).
    private static func mergeNumbers(_ words: [String]) -> [String] {
        var out: [String] = []
        var i = 0
        while i < words.count {
            let w = words[i]
            if let tens = englishTens[w] {
                if i + 1 < words.count, let u = englishUnits[words[i + 1]], (1...9).contains(u) {
                    out.append(String(tens + u)); i += 2; continue
                }
                out.append(String(tens))
            } else if let u = englishUnits[w] {
                out.append(String(u))
            } else {
                out.append(w)
            }
            i += 1
        }
        return out
    }
}
