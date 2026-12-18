import Foundation

/// Untermenü „Wachen (N)“ in der Menüleiste: je Wache eine Zeile (Titel, Art, nächster Lauf, Ende) und „Stoppen“, am Ende
/// „Alle stoppen“. Ohne Wachen kein Menü.
public enum WatchMenu {
    public enum Entry: Equatable, Sendable {
        case info(String)
        case stop(id: String)
        case separator
        case stopAll
    }

    public static func title(count: Int) -> String { L("Wachen (%lld)", count) }

    public static func entries(_ watches: [Watch], now: Date, calendar: Calendar) -> [Entry] {
        guard !watches.isEmpty else { return [] }
        var out: [Entry] = []
        for w in watches {
            out.append(.info(line(w, now: now, calendar: calendar)))
            out.append(.stop(id: w.id))
        }
        return out + [.separator, .stopAll]
    }

    /// „Wasser – Erinnerung alle 20 Min., nächste 21:50, bis 23:00“.
    public static func line(_ w: Watch, now: Date, calendar: Calendar) -> String {
        let next = w.pending ? L("läuft gleich") : L("nächste %@", WatchTime.local(w.nextRun, now: now, calendar: calendar))
        return L("%@ – %@ alle %lld Min., %@, bis %@", w.title, w.kind.title, w.interval, next,
                 WatchTime.local(w.end, now: now, calendar: calendar))
    }

    public static var stopTitle: String { L("Stoppen") }
    public static var stopAllTitle: String { L("Alle stoppen") }
}

/// Meldung einer Wache in der Insel und im Verlauf.
public struct WatchNotice: Equatable, Sendable {
    /// Wache, die die Insel per „Stopp“ beenden kann; nil bei einem Hinweis zum Ende.
    public var watchID: String?
    public var title: String
    public var text: String
    /// Kommt in den Verlauf (Treffer und Erinnerungen, nicht die Hinweise zum Ende).
    public var record: Bool
    public var foreign: Bool

    public init(watchID: String?, title: String, text: String, record: Bool, foreign: Bool) {
        self.watchID = watchID; self.title = title; self.text = text; self.record = record; self.foreign = foreign
    }

    /// Was die App zu einem Ereignis zeigt (nil: nichts).
    public static func from(_ event: WatchEvent) -> WatchNotice? {
        switch event {
        case .fired(let w):
            return WatchNotice(watchID: w.id, title: w.title, text: w.message ?? w.title, record: true, foreign: w.foreign)
        case .hit(let w, let message, let foreign):
            // `until` endet mit dem Treffer: dann gibt es nichts mehr zu stoppen.
            return WatchNotice(watchID: w.kind == .until ? nil : w.id, title: w.title, text: message, record: true, foreign: foreign)
        case .ended(let w, _, let note?):
            return WatchNotice(watchID: nil, title: w.title, text: note, record: false, foreign: false)
        case .ended, .checked, .started:
            return nil
        }
    }

    /// Eintrag im Verlauf: „[Wache „Wasser“] Zeit für ein Glas Wasser.“
    public var historyText: String { L("[Wache „%@“] %@", title, text) }
}
