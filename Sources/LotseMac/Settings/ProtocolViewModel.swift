import Foundation
import LotseCore
import Observation

/// Reiter „Protokoll“: Gespräch und Aktionen eines Tages aus dem Trace, heute live nachlaufend. Liest nur, schreibt nie.
@Observable public final class ProtocolViewModel {
    private let directory: URL
    private let today: () -> String
    private let maxEntries: Int
    @ObservationIgnored private var feed: TraceFeed
    /// Die Auswahl war „heute“: nach Mitternacht folgt sie dem neuen Tag.
    @ObservationIgnored private var followsToday = true

    /// Tage mit Datei plus heute, neueste zuerst.
    public private(set) var days: [String] = []
    public private(set) var selectedDay: String
    public private(set) var lines: [TraceLine] = []
    private var state = TraceFeed.State.missing
    private var truncated = false

    /// `today`: heutiger Tag als „yyyy-MM-dd“ in Ortszeit (wie `TraceLog` die Dateien benennt).
    public init(directory: URL, today: @escaping () -> String = ProtocolViewModel.localToday, maxEntries: Int = 2000) {
        self.directory = directory
        self.today = today
        self.maxEntries = maxEntries
        let day = today()
        selectedDay = day
        feed = TraceFeed(url: TraceReader.file(for: day, in: directory), maxEntries: maxEntries)
    }

    nonisolated public static func localToday() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    public var notice: String? {
        guard truncated, state == .ok else { return nil }
        return L("Nur die neuesten %lld Einträge; Älteres steht in der Datei.", maxEntries)
    }

    public var emptyText: String? {
        if state == .unreadable { return L("Die Protokolldatei ist nicht lesbar.") }
        guard lines.isEmpty else { return nil }
        return selectedDay == today() ? L("Heute noch keine Einträge.") : L("An diesem Tag gibt es keine Einträge.")
    }

    /// Datei des gewählten Tags, falls es sie gibt (für „Im Finder zeigen“); Stand des letzten `refresh()`.
    public private(set) var fileURL: URL?
    /// Datei oder wenigstens der Ordner ist da.
    public private(set) var canReveal = false

    public var folderURL: URL { directory }

    public func label(for day: String) -> String { TraceFormat.dayLabel(day, today: today()) }

    public func select(_ day: String) async {
        followsToday = day == today()
        switchTo(day)
        await refresh()
    }

    /// Was `refresh()` außerhalb des Main Actors ermittelt: Dateizugriffe, Parsen und Formatieren.
    private struct Snapshot: Sendable {
        var feed: TraceFeed
        /// Nur wenn sich Einträge, Zustand oder Kappung geändert haben.
        var lines: [TraceLine]?
        var listed: [String]
        var folderExists: Bool
    }

    /// Tage neu auflisten und nur das Neue der Datei lesen.
    public func refresh() async {
        let now = today()
        if followsToday, selectedDay != now { switchTo(now) }
        let (before, directory) = (feed, directory)
        let snap = await Task.detached {
            var f = before
            let changed = f.refresh()
            return Snapshot(feed: f, lines: changed ? TraceFormat.lines(f.entries) : nil, listed: TraceReader.days(in: directory),
                            folderExists: FileManager.default.fileExists(atPath: directory.path))
        }.value
        let all = (snap.listed.contains(now) ? snap.listed : [now] + snap.listed).sorted(by: >)
        if all != days { days = all }
        // Inzwischen anderer Tag gewählt: dieses Ergebnis gehört nicht mehr dazu.
        guard snap.feed.url == feed.url else { return }
        feed = snap.feed
        let file = snap.listed.contains(selectedDay) ? feed.url : nil
        if file != fileURL { fileURL = file }
        if canReveal != (file != nil || snap.folderExists) { canReveal = file != nil || snap.folderExists }
        guard let newLines = snap.lines else { return }
        lines = newLines
        state = snap.feed.state
        truncated = snap.feed.truncated
    }

    /// Solange der Reiter sichtbar ist: jede Sekunde nachsehen (ein fstat, gelesen wird nur Angehängtes).
    public func poll() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private func switchTo(_ day: String) {
        selectedDay = day
        feed = TraceFeed(url: TraceReader.file(for: day, in: directory), maxEntries: maxEntries)
        lines = []
        state = .missing
        truncated = false
        fileURL = nil
    }
}
