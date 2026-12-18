import Foundation
import Testing
@testable import LotseCore

@Suite struct NoticeTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func cleansAndCuts() throws {
        let n = try #require(Notice.make(Notice.Draft(source: " Claude Code! ", title: "Zeile 1\nZeile\u{202E}2",
                                                       text: String(repeating: "x", count: 400), priority: 9,
                                                       link: "https://example.com/pr/1"), id: "n1", now: now))
        #expect(n.source == "claudecode")
        #expect(n.title == "Zeile 1 Zeile2")
        #expect(n.text.count == Notice.maxText && n.text.hasSuffix("…"))
        #expect(n.priority == 5 && n.isUrgent)
        #expect(n.link == URL(string: "https://example.com/pr/1"))
    }

    @Test func linksOnlyHTTPWithHostAndWithoutCredentials() {
        for bad in ["file:///etc/passwd", "javascript:alert(1)", "https://", "https://user:pw@example.com", "ftp://example.com",
                    "https://example.com/" + String(repeating: "a", count: 2100)] {
            #expect(Notice.link(bad) == nil, "\(bad)")
        }
        #expect(Notice.link("http://192.168.1.5:8080/x") == URL(string: "http://192.168.1.5:8080/x"))
    }

    @Test func emptyIsDropped() {
        #expect(Notice.make(Notice.Draft(source: "x", title: " ", text: "\n"), id: "n1", now: now) == nil)
        let onlyText = Notice.make(Notice.Draft(source: "", title: "", text: "Hallo"), id: "n1", now: now)
        #expect(onlyText?.source == "notify" && onlyText?.priority == 3)
    }

    @Test func historyTextIsMarkedAndMasked() throws {
        let n = try #require(Notice.make(Notice.Draft(source: "claude", title: "PR \"42\"", text: "fertig"), id: "n1", now: now))
        #expect(n.historyText == "[Meldung claude] PR \\\"42\\\": fertig")
        #expect(n.header == "claude · PR \"42\"")
        let urgent = try #require(Notice.make(Notice.Draft(source: "claude", title: "", text: "wartet", priority: 4), id: "n2", now: now))
        #expect(urgent.header == "Dringend · claude")
    }
}

@Suite struct NoticeCenterTests {
    final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
    }

    func draft(_ title: String, source: String = "claude", priority: Int = 3, text: String = "fertig") -> Notice.Draft {
        Notice.Draft(source: source, title: title, text: text, priority: priority)
    }

    @Test func showsAndKeepsTheList() {
        let clock = Clock()
        let center = NoticeCenter(now: { clock.now })
        guard case .show(let a) = center.submit(draft("A")) else { Issue.record("A nicht gezeigt"); return }
        guard case .show(let b) = center.submit(draft("B", priority: 4)) else { Issue.record("B nicht gezeigt"); return }
        #expect(center.entries.map(\.id) == [b.id, a.id])  // dringende oben
        #expect(center.urgentCount == 1)
        center.acknowledge(b.id)
        #expect(center.entries.map(\.id) == [a.id] && center.urgentCount == 0)
        center.acknowledgeAll()
        #expect(center.entries.isEmpty)
    }

    @Test func belowMinimumIsDropped() {
        let center = NoticeCenter()
        #expect(center.submit(draft("A", priority: 2), minPriority: 3) == .dropped(.belowMinimum))
        #expect(center.entries.isEmpty)
    }

    @Test func sameNoticeIsMergedForAMinute() {
        let clock = Clock()
        let center = NoticeCenter(now: { clock.now })
        _ = center.submit(draft("A"))
        clock.now += 30
        guard case .merged(let m) = center.submit(draft("A")) else { Issue.record("nicht zusammengefasst"); return }
        #expect(m.count == 2 && center.entries.count == 1 && center.entries[0].count == 2)
        clock.now += 61
        guard case .show = center.submit(draft("A")) else { Issue.record("nach einer Minute wieder zeigen"); return }
    }

    @Test func rateLimitPerSource() {
        let clock = Clock()
        let center = NoticeCenter(now: { clock.now })
        for i in 0..<NoticeCenter.perMinute {
            guard case .show = center.submit(draft("A\(i)")) else { Issue.record("\(i) nicht gezeigt"); return }
        }
        #expect(center.submit(draft("zu viel")) == .dropped(.rateLimited))
        guard case .show = center.submit(draft("andere Quelle", source: "ntfy")) else { Issue.record("andere Quelle gesperrt"); return }
        clock.now += 61
        guard case .show = center.submit(draft("wieder")) else { Issue.record("nach einer Minute gesperrt"); return }
    }

    @Test func listLimits() {
        let clock = Clock()
        let center = NoticeCenter(now: { clock.now })
        for i in 0..<30 {
            clock.now += 61  // keine Sperre
            _ = center.submit(draft("N\(i)"))
            _ = center.submit(draft("U\(i)", priority: 5))
        }
        #expect(center.entries.filter { !$0.isUrgent }.count == NoticeCenter.maxNormal)
        #expect(center.entries.filter(\.isUrgent).count == 30)
        #expect(center.entries.first?.title == "U29" && center.entries.last?.title == "N10")
    }
}

@Suite struct NoticeMenuTests {
    @Test func entries() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Berlin")!
        let urgent = try #require(Notice.make(Notice.Draft(source: "claude", title: "lotse", text: "wartet auf dich", priority: 4,
                                                            link: "https://example.com"), id: "n2", now: now))
        var normal = try #require(Notice.make(Notice.Draft(source: "ntfy", title: "Backup", text: "ok"), id: "n1", now: now))
        normal.count = 3
        #expect(NoticeMenu.title(total: 2, urgent: 1) == "Meldungen (1 dringend)")
        #expect(NoticeMenu.title(total: 2, urgent: 0) == "Meldungen (2)")
        #expect(NoticeMenu.entries([urgent, normal], now: now, calendar: cal) == [
            .item(id: "n2", line: "claude · lotse: wartet auf dich (09:00)", link: true, urgent: true),
            .acknowledge(id: "n2"),
            .separator,
            .item(id: "n1", line: "ntfy · Backup: ok ×3 (09:00)", link: false, urgent: false),
            .separator,
            .acknowledgeAll,
        ])
        #expect(NoticeMenu.entries([], now: now, calendar: cal).isEmpty)
    }
}

@Suite struct NoticeIslandTests {
    func notice(_ title: String, _ text: String, priority: Int = 3) -> Notice {
        Notice.make(Notice.Draft(source: "claude", title: title, text: text, priority: priority), id: "n1", now: Date(timeIntervalSince1970: 0))!
    }

    @Test func linesForTheIsland() {
        #expect(notice("lotse", "wartet auf dich").island == ("claude · lotse", "wartet auf dich"))
        #expect(notice("Nur Titel", "", priority: 5).island == ("Dringend · claude", "Nur Titel"))
    }

    @Test func noticeOnlyWhenIdleAndClosesLikeAWatch() {
        var s = IslandState()
        let arrived = IslandEvent.noticeArrived(id: "n1", title: "claude · lotse", text: "fertig", link: true, urgent: false)
        let shown = IslandMode.notice(id: "n1", title: "claude · lotse", text: "fertig", link: true, urgent: false)
        s.reduce(.pttShow)
        s.reduce(arrived)
        #expect(s.mode == .listening(transcript: ""))
        s.reduce(.pttDiscard)
        s.reduce(arrived)
        #expect(s.mode == shown && !s.mode.isUserTurn && IndicatorPose.of(s.mode) == .watch)
        s.reduce(.pttShow)
        s.reduce(.pttDiscard)
        #expect(s.mode == shown)  // verworfenes Zuhören zeigt sie wieder
        s.reduce(.timeout)
        #expect(s.mode == .idle)
    }
}
