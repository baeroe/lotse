import Foundation
import os

/// Claude-Code-Sitzungen (Design-Nachtrag Leitstelle): Liste von `claude agents --json` und Hook-Ereignisse vom Socket ins
/// `SessionBook`, gehaltene Hooks (`ClaudeResponder`) bis zur Antwort des Nutzers oder bis die Sitzung weiterläuft, daraus
/// Meldungen und „Das musst du tun“. Entscheidet nie selbst: `answer` ruft nur die App nach einer Handlung des Nutzers auf.
public final class Leitstelle: @unchecked Sendable {
    public let book: SessionBook
    /// Liste oder Einträge geändert (beliebiger Thread).
    private let onChanged: @Sendable () -> Void
    /// Meldung zu einem neuen Eintrag (beliebiger Thread).
    private let onNotice: @Sendable (Notice.Draft) -> Void
    /// Letzte Antwort von Claude (`Stop`) für „was geht ab“ (Sitzung, Text; beliebiger Thread).
    private let onStopMessage: @Sendable (String, String) -> Void
    private let fetch: ClaudeAgentsFeed.Fetch
    private let alive: @Sendable (Int32) -> Bool
    private let holdSeconds: Int

    private let home: URL
    private let log = Logger(subsystem: "dev.hauss.lotse", category: "sessions")
    private let responders = OSAllocatedUnfairLock(initialState: [String: ClaudeResponder]())
    private let options = OSAllocatedUnfairLock(initialState: NoticeSettings.Agents())
    private let enabledFlag = OSAllocatedUnfairLock(initialState: false)
    private let queue = DispatchQueue(label: "dev.hauss.lotse.claude-hooks")
    private let feedState = OSAllocatedUnfairLock<(task: Task<Void, Never>?, feed: ClaudeAgentsFeed?)>(initialState: (nil, nil))

    /// `fetch` nil: `claude agents --json` aus dem PATH bzw. den üblichen Orten.
    public init(home: URL, now: @escaping @Sendable () -> Date = { Date() }, fetch: ClaudeAgentsFeed.Fetch? = nil,
                alive: @escaping @Sendable (Int32) -> Bool = ProcessScan.isAlive, holdSeconds: Int = ClaudeHookCommand.holdSeconds,
                onChanged: @escaping @Sendable () -> Void, onNotice: @escaping @Sendable (Notice.Draft) -> Void,
                onStopMessage: @escaping @Sendable (String, String) -> Void = { _, _ in }) {
        self.onStopMessage = onStopMessage
        self.home = home
        self.book = SessionBook(now: now)
        self.fetch = fetch ?? ClaudeAgentsFeed.cliFetch(claude: {
            ClaudeAgents.locate(path: ProcessInfo.processInfo.environment["PATH"], home: home)
        }, home: home)
        self.alive = alive
        self.holdSeconds = holdSeconds
        self.onChanged = onChanged
        self.onNotice = onNotice
    }

    public var enabled: Bool { enabledFlag.withLock { $0 } }

    /// Nach jedem Laden der Einstellungen: Liste starten/stoppen, Schalter der Meldungen.
    public func apply(enabled: Bool, agents: NoticeSettings.Agents) {
        options.withLock { $0 = agents }
        let was = enabledFlag.withLock { old in defer { old = enabled }; return old }
        let running = feedState.withLock { $0.task != nil }
        guard was != enabled || enabled != running else { return }
        feedState.withLock { s in s.task?.cancel(); s = (nil, nil) }
        guard enabled else {
            releaseAll()
            return
        }
        let book = self.book, alive = self.alive
        let feed = ClaudeAgentsFeed(fetch: fetch, watchDirectory: home.appendingPathComponent(".claude/sessions", isDirectory: true)) { [weak self] list, taken in
            self?.handle(book.apply(list: list, taken: taken, alive: alive))
        }
        let task = Task.detached { await feed.run() }
        feedState.withLock { $0 = (task, feed) }
    }

    /// Einmal die Liste holen (Tests).
    func refreshNow() async {
        let book = self.book, alive = self.alive
        await ClaudeAgentsFeed(fetch: fetch, watchDirectory: nil) { [weak self] list, taken in
            self?.handle(book.apply(list: list, taken: taken, alive: alive))
        }.once()
    }

    /// Vom Socket (beliebiger Thread). Ohne eingeschaltete Sitzungen: sofort frei.
    public func receive(_ event: ClaudeHookEvent, responder: ClaudeResponder?) {
        guard enabled else {
            responder?.reply(ClaudeHookReply.release)
            return
        }
        let update = book.apply(event)
        if let request = update.hold, let responder {
            responders.withLock { $0[request] = responder }
            responder.watch(on: queue) { [weak self] in self?.gone(request) }
            queue.asyncAfter(deadline: .now() + .seconds(holdSeconds)) { [weak self] in self?.expire(request) }
        } else {
            responder?.reply(ClaudeHookReply.release)
        }
        handle(update)
        if event.event == .stop, let message = event.message, !message.isEmpty { onStopMessage(event.sessionID, message) }
        if event.event == .sessionStart { feedState.withLock { $0.feed }?.refresh() }
    }

    /// Antwort des Nutzers (Taste, Klick, bestätigte Rückfrage) an den gehaltenen Hook.
    /// nil: zugestellt.
    public func answer(_ item: String, _ answer: AttentionItem.Answer) -> SessionBook.AnswerProblem? {
        switch book.prepareAnswer(item, answer) {
        case .failure(let p): return p
        case .success(let prepared):
            guard let responder = responders.withLock({ $0.removeValue(forKey: prepared.request) }), responder.reply(prepared.reply) else {
                handle(book.requestGone(prepared.request))
                return .notOpen
            }
            log.info("Antwort an Claude Code zugestellt (\(answer.key, privacy: .public))")
            handle(book.answered(item))
            return nil
        }
    }

    /// Ort für den Sprung. Ohne Hook (nur aus der Liste) liest Lotse tmux und Terminal aus der Umgebung des claude-Prozesses
    /// (`KERN_PROCARGS2`, nur eigene Prozesse) und das tty über libproc.
    public func location(session: String, environment: (Int32) -> [String: String]? = ProcessScan.environment(of:),
                         tty: (Int32) -> String? = ProcessScan.tty(of:)) -> SessionLocation? {
        guard var l = book.location(session: session) else { return nil }
        if let pid = l.pid, l.tty == nil, l.tmuxPane == nil, l.termProgram == nil, let env = environment(pid) {
            let found = SessionLocation.from(environment: env, pid: pid, tty: tty(pid))
            l = found
        }
        return l
    }

    public func dismiss(_ item: String) { handle(book.dismiss(item)) }

    public func jumped(session: String) { handle(book.seen(session: session)) }

    public func prune() { handle(book.prune(alive: alive)) }

    public func addNotice(_ line: String) { handle(book.addNotice(line)) }

    public func setSummary(_ line: String?, session: String) { handle(book.setSummary(line, session: session)) }

    /// Zahl der gehaltenen Hooks (Tests).
    var holding: Int { responders.withLock { $0.count } }

    /// Beim Beenden: alle gehaltenen Hooks frei (das Terminal fragt weiter).
    public func stop() {
        feedState.withLock { s in s.task?.cancel(); s = (nil, nil) }
        releaseAll()
    }

    private func releaseAll() {
        let all = responders.withLock { r in defer { r = [:] }; return Array(r.values) }
        for r in all { r.reply(ClaudeHookReply.release) }
    }

    private func gone(_ request: String) {
        guard responders.withLock({ $0.removeValue(forKey: request) }) != nil else { return }
        handle(book.requestGone(request))
    }

    private func expire(_ request: String) {
        guard let r = responders.withLock({ $0.removeValue(forKey: request) }) else { return }
        r.reply(ClaudeHookReply.release)
        handle(book.requestGone(request))
    }

    private func handle(_ update: SessionBook.Update) {
        for request in update.released {
            responders.withLock { $0.removeValue(forKey: request) }?.reply(ClaudeHookReply.release)
        }
        guard update.changed || !update.added.isEmpty else { return }
        let opts = options.withLock { $0 }
        for d in update.added.compactMap({ Self.notice(for: $0, options: opts) }) { onNotice(d) }
        onChanged()
    }

    /// Meldung zu einem neuen Eintrag: Freigabe, Frage, Fehler „wartet auf dich“ (4), fertig (3); Meldungen nicht (die gab es schon).
    public static func notice(for item: AttentionItem, options: NoticeSettings.Agents) -> Notice.Draft? {
        switch item.kind {
        case .permission, .question, .error:
            guard options.waiting else { return nil }
            return Notice.Draft(source: "claude", title: "", text: item.title, priority: 4)
        case .done:
            guard options.done else { return nil }
            return Notice.Draft(source: "claude", title: "", text: item.title, priority: 3)
        case .notice:
            return nil
        }
    }
}
