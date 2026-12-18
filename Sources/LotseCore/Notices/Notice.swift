import Foundation

/// Eine Meldung von außen (Agenten, `Lotse notify`, ntfy; Design-Nachtrag Meldungen): wird nur angezeigt, löst nie einen
/// Modell-Zug oder ein Werkzeug aus. Alles darin ist Fremdinhalt: geprüft, gekürzt, Unsichtbares entfernt.
public struct Notice: Equatable, Sendable, Identifiable {
    public static let maxSource = 24, maxTitle = 80, maxText = 300, maxLink = 2000
    /// Ab hier dringend (wie ntfy „high“/„urgent“): bleibt in der Liste, bis man sie abhakt.
    public static let urgentPriority = 4

    public var id: String
    /// Kurz, klein, `[a-z0-9._-]` (z. B. `claude`, `ntfy`).
    public var source: String
    public var title: String
    public var text: String
    /// 1–5 wie ntfy (3 normal).
    public var priority: Int
    /// Nur http(s) mit Host, ohne Anmeldedaten; geöffnet nur auf Klick.
    public var link: URL?
    public var time: Date
    /// Zusammengefasste gleiche Meldungen.
    public var count = 1

    public var isUrgent: Bool { priority >= Self.urgentPriority }

    /// Was eine Quelle liefert, ungeprüft.
    public struct Draft: Equatable, Sendable {
        public var source: String
        public var title: String
        public var text: String
        public var priority: Int?
        public var link: String?

        public init(source: String, title: String, text: String, priority: Int? = nil, link: String? = nil) {
            self.source = source; self.title = title; self.text = text; self.priority = priority; self.link = link
        }
    }

    /// Geprüft und gekürzt; nil, wenn weder Titel noch Text etwas enthalten.
    public static func make(_ d: Draft, id: String, now: Date) -> Notice? {
        let title = clean(d.title, limit: maxTitle), text = clean(d.text, limit: maxText)
        guard !title.isEmpty || !text.isEmpty else { return nil }
        return Notice(id: id, source: source(d.source), title: title, text: text, priority: min(5, max(1, d.priority ?? 3)),
                      link: link(d.link), time: now)
    }

    /// Klein, nur `[a-z0-9._-]`; leer → `notify`.
    public static func source(_ raw: String) -> String {
        let s = String(raw.lowercased().unicodeScalars.filter { ("a"..."z").contains($0) || ("0"..."9").contains($0) || "._-".unicodeScalars.contains($0) }
            .map(Character.init).prefix(maxSource))
        return s.isEmpty ? "notify" : s
    }

    /// Eine Zeile: Unsichtbares fällt weg, Zeilenwechsel und Leerraum werden ein Leerzeichen, gekürzt mit „…“.
    public static func clean(_ raw: String, limit: Int) -> String {
        let flat = ChangeText.cleaned(raw).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return flat.count > limit ? String(flat.prefix(limit - 1)) + "…" : flat
    }

    /// Nur http/https mit Host, ohne Anmeldedaten, höchstens `maxLink` Zeichen.
    public static func link(_ raw: String?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty, raw.count <= maxLink,
              let c = URLComponents(string: raw), let scheme = c.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = c.host, !host.isEmpty, c.user == nil, c.password == nil else { return nil }
        return c.url
    }

    /// Kopfzeile in Insel und Menü: „claude · lotse“, dringend „Dringend · claude · lotse“ (ohne Titel nur die Quelle).
    public var header: String {
        let base = title.isEmpty ? source : "\(source) · \(title)"
        return isUrgent ? L("Dringend · %@", base) : base
    }

    /// Zwei Zeilen für die Insel: klein oben Quelle (dringend mit „Dringend · “) und Titel, groß der Text; ohne Text steht der
    /// Titel groß und oben nur die Quelle.
    public var island: (title: String, text: String) {
        guard text.isEmpty else { return (header, text) }
        return (isUrgent ? L("Dringend · %@", source) : source, title)
    }

    /// Eintrag im Verlauf (Fremdinhalt, maskiert): „[Meldung claude] lotse: wartet auf dich“.
    public var historyText: String {
        let body = title.isEmpty ? ForeignText.line(text, limit: Self.maxText)
            : "\(ForeignText.line(title, limit: Self.maxTitle)): \(ForeignText.line(text, limit: Self.maxText))"
        return L("[Meldung %@] %@", source, body)
    }
}
