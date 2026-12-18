import AppKit
import LotseCore
import LotseMac
import os

/// Meldungen von außen (Design-Nachtrag Meldungen): startet und stoppt die Quellen nach `Settings.notices` (Socket für
/// `Lotse notify` und die Hooks von Claude Code, ntfy), reicht Meldungen durch das `NoticeCenter` und meldet Neues an die App.
/// Hook-Ereignisse gehen an die `Leitstelle` (Design-Nachtrag Leitstelle). Startet nie einen Zug und ruft nie ein Werkzeug auf.
final class NoticeHub {
    let center = NoticeCenter()
    /// Neue Meldung zum Zeigen (Insel, Ton, Verlauf).
    var onShow: ((Notice) -> Void)?
    /// Liste geändert (Menü, Punkt in der Menüleiste).
    var onListChanged: (() -> Void)?

    private let home: LotseHome
    private let log = Logger(subsystem: "dev.hauss.lotse", category: "notices")
    private var config = NoticeSettings()
    private var sessionsOn = false
    private var configured = false
    private var ntfy: Task<Void, Never>?
    private var socket: NoticeSocketServer?
    /// Bekommt die Hook-Ereignisse von Claude Code (beliebiger Thread).
    private let claude: @Sendable (ClaudeHookEvent, ClaudeResponder?) -> Void

    init(home: LotseHome, claude: @escaping @Sendable (ClaudeHookEvent, ClaudeResponder?) -> Void) {
        self.home = home
        self.claude = claude
    }

    /// Nach jedem Laden der Einstellungen (wirksamer Stand: ein unbestätigter ntfy-Feed ist hier noch nicht drin).
    func apply(_ notices: NoticeSettings, sessions settings: SessionSettings) {
        let old = config, oldSessions = sessionsOn
        config = notices
        sessionsOn = settings.enabled
        defer { configured = true }
        if !configured || old.notify.enabled != notices.notify.enabled || oldSessions != settings.enabled {
            socket?.stop()
            socket = nil
            if notices.notify.enabled || settings.enabled {
                let server = NoticeSocketServer(path: NoticeSocketServer.path(in: home), onNotice: notices.notify.enabled ? deliverer() : nil,
                                                onClaude: settings.enabled ? claude : nil)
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
