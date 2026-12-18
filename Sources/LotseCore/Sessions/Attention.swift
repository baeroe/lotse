import Foundation

/// Ein Eintrag in „Das musst du tun“ (Design-Nachtrag Leitstelle, Abschnitt 3). Titel und Zeile fürs Modell formuliert Lotse;
/// Fremdes (Ordner, Befehl, Frage, Antwort des Agenten) steht nur bereinigt und gekürzt darin.
public struct AttentionItem: Equatable, Sendable, Identifiable {
    /// Reihenfolge der Gruppen: Freigaben und Fragen, Fehler, fertig, Meldungen.
    public enum Kind: String, Sendable {
        case permission, question, error, done, notice

        /// Wartet auf den Nutzer (Freigabe, Frage).
        public var waitsForUser: Bool { self == .permission || self == .question }

        var group: Int {
            switch self {
            case .permission, .question: 0
            case .error: 1
            case .done: 2
            case .notice: 3
            }
        }
    }

    /// Was der Nutzer direkt antworten kann.
    public enum Answer: Equatable, Sendable {
        case allow, deny
        /// Option einer Frage (Index ab 0, Beschriftung).
        case option(Int, String)

        /// Englisch fürs Modell und für `attention_answer`.
        public var key: String {
            switch self {
            case .allow: "allow"
            case .deny: "deny"
            case .option(let i, _): "\(i + 1)"
            }
        }
    }

    public static let maxDetail = 400, maxPreview = 120

    /// Kurz (`a3`), stabil, solange der Eintrag besteht.
    public var id: String
    /// Kennung der Sitzung (leer bei Meldungen).
    public var session: String
    public var kind: Kind
    /// Projekt: Ordnername der Sitzung, sonst ihr Name.
    public var place: String
    /// Werkzeug und Vorschau (Freigabe).
    public var tool: String?
    public var preview: String?
    /// Frage (Frage) bzw. letzte Antwort des Agenten (fertig) bzw. Fehler; bei Meldungen der Satz.
    public var detail: String?
    public var since: Date
    public var answers: [Answer]
    /// Nur aus der Liste bekannt (kein Hook): Lotse kann nur hinführen.
    public var fromListOnly: Bool
    /// „Was geht ab“ der Sitzung (lokales Modell, bereinigt), nur zur Anzeige.
    public var summary: String?

    public init(id: String, session: String, kind: Kind, place: String, tool: String? = nil, preview: String? = nil, detail: String? = nil,
                since: Date, answers: [Answer] = [], fromListOnly: Bool = false, summary: String? = nil) {
        self.summary = summary
        self.id = id; self.session = session; self.kind = kind; self.place = place; self.tool = tool; self.preview = preview
        self.detail = detail; self.since = since; self.answers = answers; self.fromListOnly = fromListOnly
    }

    public var canAnswer: Bool { !answers.isEmpty }

    /// Sortiert: Gruppe, dann älteste zuerst.
    public static func sorted(_ items: [AttentionItem]) -> [AttentionItem] {
        items.sorted { a, b in
            a.kind.group != b.kind.group ? a.kind.group < b.kind.group : (a.since != b.since ? a.since < b.since : a.id < b.id)
        }
    }

    static func clean(_ s: String?, _ limit: Int) -> String? {
        guard let s else { return nil }
        let c = Notice.clean(s, limit: limit)
        return c.isEmpty ? nil : c
    }

    /// Befehl/Datei in Backticks, ohne Backticks darin.
    static func code(_ s: String) -> String { "`" + s.replacingOccurrences(of: "`", with: "'") + "`" }
    /// Fürs Modell in Anführungszeichen statt Backticks (sonst übernimmt es sie als Markdown in die gesprochene Antwort).
    static func quoted(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "'") + "\"" }

    enum Action { case run, edit, fetch, use }

    var action: Action {
        switch tool {
        case "Bash"?: preview == nil ? .use : .run
        case "Edit"?, "Write"?, "MultiEdit"?, "NotebookEdit"?: preview == nil ? .use : .edit
        case "WebFetch"?: preview == nil ? .use : .fetch
        default: .use
        }
    }

    /// Titel für Liste, Menü und Insel (Sprache der Oberfläche).
    public var title: String {
        switch kind {
        case .permission:
            if fromListOnly { return L("Claude in %@ wartet auf eine Freigabe", place) }
            let p = Self.code(preview ?? "")
            switch action {
            case .run: return L("Claude in %@ will %@ ausführen", place, p)
            case .edit: return L("Claude in %@ will %@ ändern", place, p)
            case .fetch: return L("Claude in %@ will %@ abrufen", place, p)
            case .use: return L("Claude in %@ will %@ verwenden", place, tool ?? "?")
            }
        case .question:
            return fromListOnly || detail == nil ? L("Claude in %@ hat eine Frage", place) : L("Claude in %@ fragt: %@", place, detail ?? "")
        case .error: return L("Claude in %@ ist mit einem Fehler stehen geblieben", place)
        case .done: return L("Claude in %@ ist fertig", place)
        case .notice: return detail ?? ""
        }
    }

    /// Eine Zeile fürs Modell (englisch, Fremdes in Anführungszeichen).
    public var modelLine: String {
        let p = "\"\(place)\""
        var line: String
        switch kind {
        case .permission:
            if fromListOnly {
                line = "Claude in \(p) waits for a permission (details only in the terminal)"
            } else {
                switch action {
                case .run: line = "Claude in \(p) wants to run \(Self.quoted(preview ?? ""))"
                case .edit: line = "Claude in \(p) wants to edit \(Self.quoted(preview ?? ""))"
                case .fetch: line = "Claude in \(p) wants to fetch \(Self.quoted(preview ?? ""))"
                case .use: line = "Claude in \(p) wants to use \(tool ?? "a tool")"
                }
            }
        case .question:
            line = fromListOnly || detail == nil ? "Claude in \(p) has a question (only in the terminal)"
                : "Claude in \(p) asks: \"\(detail ?? "")\""
        case .error: line = "Claude in \(p) stopped with an error" + (detail.map { ": \"\($0)\"" } ?? "")
        case .done: line = "Claude in \(p) is done" + (detail.map { ", last answer: \"\($0)\"" } ?? "")
        case .notice: line = "Notice: \"\(detail ?? "")\""
        }
        if !answers.isEmpty {
            let options = answers.map { a -> String in
                if case .option(_, let label) = a { return "\(a.key) = \"\(label)\"" }
                return a.key
            }
            line += " (answers: " + options.joined(separator: ", ") + ")"
        } else if kind == .permission || kind == .question {
            line += " (cannot be answered from Lotse; jump there)"
        }
        return line
    }
}
