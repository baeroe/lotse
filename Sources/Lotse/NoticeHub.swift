import AppKit
import LotseCore
import LotseMac
import os

/// Meldungen von außen (Design-Nachtrag Meldungen) und Agenten-Sitzungen (Design-Nachtrag Sitzungen): startet und stoppt die
/// Quellen nach `Settings.notices`/`sessions` (herdr, Socket für `Lotse notify` und `Lotse session`, ntfy, Prozess-Erkennung),
/// reicht alles durch das `NoticeCenter` bzw. das `SessionBook` und meldet Neues an die App. Meldungen zu Agenten entstehen aus
/// Zustandswechseln im Buch. Startet nie einen Zug und ruft nie ein Werkzeug auf.
final class NoticeHub {
    let center = NoticeCenter()
    let sessions = SessionBook()
    /// Sitzungen geändert (Pills, Menü); auf dem Main Actor.
    var onSessionsChanged: (() -> Void)?
    /// Neue Meldung zum Zeigen (Insel, Ton, Verlauf).
    var onShow: ((Notice) -> Void)?
    /// Liste geändert (Menü, Punkt in der Menüleiste).
    var onListChanged: (() -> Void)?

    private let home: LotseHome
    private let log = Logger(subsystem: "dev.hauss.lotse", category: "notices")
    private var config = NoticeSettings()
    private var sessionConfig = SessionSettings()
    private var configured = false
    private var herdr: Task<Void, Never>?
    private var processes: Task<Void, Never>?
    private var ntfy: Task<Void, Never>?
    private var socket: NoticeSocketServer?
    /// Schalter „Wartet auf dich“/„Ist fertig“, gelesen bei jedem Wechsel (Umschalten ohne Neuverbinden).
    private let sessionOptions = OSAllocatedUnfairLock(initialState: SessionChange.Options())

    init(home: LotseHome) { self.home = home }

    /// Nach jedem Laden der Einstellungen (wirksamer Stand: ein unbestätigter ntfy-Feed ist hier noch nicht drin).
    func apply(_ notices: NoticeSettings, sessions settings: SessionSettings) {
        let old = config, oldSessions = sessionConfig
        config = notices
        sessionConfig = settings
        sessionOptions.withLock { $0 = SessionChange.Options(waiting: notices.herdr.blocked, done: notices.herdr.done) }
        defer { configured = true }
        if !configured || old.herdr.enabled != notices.herdr.enabled {
            herdr?.cancel()
            herdr = nil
            if notices.herdr.enabled {
                let feed = HerdrFeed(socket: HerdrSocket(path: HerdrSocket.defaultPath()), book: self.sessions,
                                     onChange: sessionChanger(), onList: sessionLister())
                herdr = Task.detached { await feed.run() }
            }
        }
        if !configured || oldSessions.processes != settings.processes {
            processes?.cancel()
            processes = nil
            if settings.processes {
                let feed = ProcessFeed(book: self.sessions, onList: sessionLister())
                processes = Task.detached { await feed.run() }
            }
        }
        if !configured || old.notify.enabled != notices.notify.enabled || oldSessions.hooks != settings.hooks {
            socket?.stop()
            socket = nil
            if notices.notify.enabled || settings.hooks {
                let book = self.sessions, changed = sessionChanger(), listed = sessionLister()
                let onSession: (@Sendable (SessionReport) -> Void)?
                if settings.hooks {
                    onSession = { report in
                        if let change = book.report(report) { changed(change) } else { listed() }
                    }
                } else {
                    onSession = nil
                }
                let server = NoticeSocketServer(path: NoticeSocketServer.path(in: home), onNotice: notices.notify.enabled ? deliverer() : nil,
                                                onSession: onSession)
                do {
                    try server.start()
                    socket = server
                } catch {
                    log.error("notify.sock nicht geöffnet: \(String(describing: error), privacy: .public)")
                }
            }
        }
        if !configured || old.ntfy != notices.ntfy {
            ntfy?.cancel()
            ntfy = nil
            if notices.ntfy.target != nil {
                let feed = NtfyFeed(server: notices.ntfy.server, topic: notices.ntfy.topic, token: { Keychain.get(NtfyFeed.tokenName) },
                                    deliver: deliverer())
                ntfy = Task.detached { await feed.run() }
            }
        }
    }

    /// Aus beliebigem Thread: weiter auf den Main Actor.
    private func deliverer() -> @Sendable (Notice.Draft) -> Void {
        { [weak self] draft in Task { @MainActor in self?.submit(draft) } }
    }

    /// Wechsel einer Sitzung: Meldung nach den Schaltern, dann Liste neu.
    private func sessionChanger() -> @Sendable (SessionChange) -> Void {
        let options = sessionOptions
        return { [weak self] change in
            let draft = change.notice(options.withLock { $0 })
            Task { @MainActor in
                if let draft { self?.submit(draft) }
                self?.onSessionsChanged?()
            }
        }
    }

    private func sessionLister() -> @Sendable () -> Void {
        { [weak self] in Task { @MainActor in self?.onSessionsChanged?() } }
    }

    /// Auch für die Probe-Meldung aus dem Reiter.
    func submit(_ draft: Notice.Draft) {
        switch center.submit(draft, minPriority: config.minPriority) {
        case .show(let n):
            onListChanged?()
            onShow?(n)
        case .merged:
            onListChanged?()
        case .dropped:
            break
        }
    }

    func acknowledge(_ id: String) {
        center.acknowledge(id)
        onListChanged?()
    }

    func acknowledgeAll() {
        center.acknowledgeAll()
        onListChanged?()
    }

    func stop() {
        herdr?.cancel()
        processes?.cancel()
        ntfy?.cancel()
        socket?.stop()
        socket = nil
    }

    /// Ton beim Zeigen; leer = keiner. Nur Namen (aus `/System/Library/Sounds`), kein Pfad.
    func playSound(for notice: Notice) {
        let name = notice.isUrgent ? config.urgentSound : config.sound
        guard !name.isEmpty else { return }
        NSSound(named: NSSound.Name(name))?.play()
    }

    var speaks: Bool { config.speak }
}
