import Foundation
import os

/// Sammelt Meldungen aller Quellen: prüft und kürzt (`Notice.make`), verwirft unter der Mindest-Priorität, begrenzt je Quelle
/// (`perMinute`), fasst Gleiches zusammen und hält die Liste fürs Menü. Zeigt selbst nichts an und startet nie einen Zug.
public final class NoticeCenter: Sendable {
    public enum Outcome: Equatable, Sendable {
        /// Neu: zeigen (Insel, Ton, Verlauf).
        case show(Notice)
        /// Gleiche Meldung vor Kurzem: nur gezählt, nicht noch einmal gezeigt.
        case merged(Notice)
        case dropped(Reason)
    }

    public enum Reason: String, Sendable { case empty, belowMinimum, rateLimited }

    /// Neue Meldungen je Quelle und Minute; mehr fällt weg.
    public static let perMinute = 8
    /// So lange gilt eine gleiche Meldung (Quelle, Titel, Text) als Wiederholung (gegen Fluten; ein Agent, der fünf Minuten später wieder wartet, meldet sich neu).
    public static let mergeWindow: TimeInterval = 60
    public static let maxNormal = 20
    public static let maxUrgent = 50

    private struct State {
        var entries: [Notice] = []
        var shown: [String: [Date]] = [:]
        var seq = 0
        var limited: Set<String> = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let now: @Sendable () -> Date
    private static let log = Logger(subsystem: "dev.hauss.lotse", category: "notices")

    public init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

    public func submit(_ draft: Notice.Draft, minPriority: Int = 1) -> Outcome {
        let t = now()
        return state.withLock { st in
            guard var n = Notice.make(draft, id: "n\(st.seq + 1)", now: t) else { return .dropped(.empty) }
            guard n.priority >= minPriority else { return .dropped(.belowMinimum) }
            if let i = st.entries.firstIndex(where: { $0.source == n.source && $0.title == n.title && $0.text == n.text
                && t.timeIntervalSince($0.time) < Self.mergeWindow }) {
                var m = st.entries.remove(at: i)
                m.count += 1
                m.time = t
                m.priority = max(m.priority, n.priority)
                m.link = n.link ?? m.link
                st.entries.insert(m, at: 0)
                return .merged(m)
            }
            let recent = (st.shown[n.source] ?? []).filter { t.timeIntervalSince($0) < 60 }
            guard recent.count < Self.perMinute else {
                if st.limited.insert(n.source).inserted {
                    Self.log.error("Meldungen von \(n.source, privacy: .public): mehr als \(Self.perMinute) je Minute, der Rest fällt weg")
                }
                st.shown[n.source] = recent
                return .dropped(.rateLimited)
            }
            st.limited.remove(n.source)
            st.shown[n.source] = recent + [t]
            st.seq += 1
            n.id = "n\(st.seq)"
            st.entries.insert(n, at: 0)
            Self.trim(&st.entries)
            return .show(n)
        }
    }

    /// Ältere über den Grenzen fallen weg (je Art getrennt).
    private static func trim(_ entries: inout [Notice]) {
        var normal = 0, urgent = 0
        entries = entries.filter { n in
            if n.isUrgent { urgent += 1; return urgent <= maxUrgent }
            normal += 1
            return normal <= maxNormal
        }
    }

    /// Dringende zuerst, je Art neueste zuerst.
    public var entries: [Notice] {
        state.withLock { st in st.entries.filter(\.isUrgent) + st.entries.filter { !$0.isUrgent } }
    }

    public var urgentCount: Int { state.withLock { $0.entries.filter(\.isUrgent).count } }

    public func notice(_ id: String) -> Notice? { state.withLock { $0.entries.first { $0.id == id } } }

    public func acknowledge(_ id: String) { state.withLock { $0.entries.removeAll { $0.id == id } } }

    public func acknowledgeAll() { state.withLock { $0.entries.removeAll() } }
}

/// Untermenü „Meldungen“ in der Menüleiste: dringende oben mit „Abhaken“, darunter die letzten normalen, am Ende „Alle
/// abhaken“. Ohne Meldungen kein Menü.
public enum NoticeMenu {
    public enum Entry: Equatable, Sendable {
        case item(id: String, line: String, link: Bool, urgent: Bool)
        case acknowledge(id: String)
        case separator
        case acknowledgeAll
    }

    public static func title(total: Int, urgent: Int) -> String {
        urgent > 0 ? L("Meldungen (%lld dringend)", urgent) : L("Meldungen (%lld)", total)
    }

    public static func entries(_ notices: [Notice], now: Date, calendar: Calendar) -> [Entry] {
        guard !notices.isEmpty else { return [] }
        let urgent = notices.filter(\.isUrgent), normal = notices.filter { !$0.isUrgent }
        var out: [Entry] = []
        for n in urgent {
            out.append(.item(id: n.id, line: line(n, now: now, calendar: calendar), link: n.link != nil, urgent: true))
            out.append(.acknowledge(id: n.id))
        }
        if !urgent.isEmpty, !normal.isEmpty { out.append(.separator) }
        for n in normal { out.append(.item(id: n.id, line: line(n, now: now, calendar: calendar), link: n.link != nil, urgent: false)) }
        return out + [.separator, .acknowledgeAll]
    }

    /// „claude · lotse: wartet auf dich ×2 (21:50)“.
    public static func line(_ n: Notice, now: Date, calendar: Calendar) -> String {
        let head = n.title.isEmpty ? n.source : "\(n.source) · \(n.title)"
        let body = n.text.isEmpty ? head : "\(head): \(n.text)"
        let cut = body.count > 90 ? String(body.prefix(89)) + "…" : body
        return cut + (n.count > 1 ? " ×\(n.count)" : "") + " (\(WatchTime.clock(n.time, calendar: calendar)))"
    }

    public static var acknowledgeTitle: String { L("Abhaken") }
    public static var acknowledgeAllTitle: String { L("Alle abhaken") }
}
