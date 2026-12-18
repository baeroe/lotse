import Foundation
import Testing
@testable import LotseCore

@Suite struct SessionBookTests {
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var t = Date(timeIntervalSince1970: 1_000_000)
        var now: Date { lock.withLock { t } }
        func advance(_ s: TimeInterval) { lock.withLock { t += s } }
    }

    func book(_ clock: Clock) -> SessionBook { SessionBook(now: { clock.now }) }

    func hook(_ name: ClaudeHookEvent.Name, _ id: String = "s1", tool: String? = nil, preview: String? = nil, hold: Bool = false,
              agent: String? = nil, message: String? = nil, cwd: String = "/Users/sam/dev/shop") -> ClaudeHookEvent {
        ClaudeHookEvent(event: name, sessionID: id, cwd: cwd, agentID: agent, toolName: tool, preview: preview, message: message, hold: hold,
                        location: SessionLocation(pid: 4242, tty: "/dev/ttys004"))
    }

    func agent(_ status: ClaudeAgent.Status, id: String = "s1", wait: String? = nil, pid: Int32 = 4242) -> ClaudeAgent {
        ClaudeAgent(sessionID: id, pid: pid, status: status, waitingFor: wait, name: "Checkout reparieren", cwd: "/Users/sam/dev/shop")
    }

    static let question = ClaudeHookEvent.Question(question: "Welche Datenbank?", options: ["SQLite", "Postgres"])

    @Test func permissionLifecycle() throws {
        let clock = Clock(), b = book(clock)
        _ = b.apply(hook(.sessionStart))
        _ = b.apply(hook(.userPromptSubmit))
        clock.advance(1)
        let u = b.apply(hook(.permissionRequest, tool: "Bash", preview: "rm -rf build", hold: true))
        let item = try #require(u.added.first)
        #expect(u.hold == "r1" && u.added.count == 1)
        #expect(item.kind == .permission && item.place == "shop" && item.answers == [.allow, .deny])
        #expect(item.title == "Claude in shop will `rm -rf build` ausführen")
        #expect(item.modelLine == "Claude in \"shop\" wants to run \"rm -rf build\" (answers: allow, deny)")
        #expect(b.sessions.first?.state == .waiting)
        // Antwort des Nutzers: zuerst vorbereiten, nach dem Zustellen weg.
        #expect(b.prepareAnswer(item.id, .allow) == .success(.init(request: "r1", reply: ClaudeHookReply.permission(allow: true))))
        #expect(b.prepareAnswer(item.id, .option(0, "x")) == .failure(.wrongAnswer))
        #expect(b.answered(item.id).changed)
        #expect(b.attention.isEmpty && b.sessions.first?.state == .working)
        #expect(b.prepareAnswer(item.id, .allow) == .failure(.notOpen))
    }

    /// Das Terminal war schneller: das Werkzeug läuft (PostToolUse), Interrupt (abgelehnt) oder ein neuer Prompt geben den Hook frei.
    @Test func sessionContinuingReleasesTheHook() throws {
        let clock = Clock(), b = book(clock)
        #expect(b.apply(hook(.permissionRequest, tool: "Bash", preview: "make", hold: true)).hold == "r1")
        // Ein anderes Werkzeug (parallel) läuft: die Anfrage bleibt.
        #expect(b.apply(hook(.postToolUse, tool: "Read", preview: "/x")).released.isEmpty)
        #expect(b.attention.count == 1)
        #expect(b.apply(hook(.postToolUse, tool: "Bash", preview: "make")).released == ["r1"])
        #expect(b.attention.isEmpty)
        _ = b.apply(hook(.permissionRequest, tool: "Bash", preview: "make", hold: true))
        #expect(b.apply(hook(.interrupt)).released == ["r2"])
        _ = b.apply(hook(.permissionRequest, tool: "Bash", preview: "make", hold: true))
        // Eine neue Anfrage derselben Sitzung ersetzt die alte.
        let u = b.apply(hook(.permissionRequest, tool: "Edit", preview: "/x/a.swift", hold: true))
        #expect(u.released == ["r3"] && u.hold == "r4")
        #expect(b.attention.map(\.title) == ["Claude in shop will `/x/a.swift` ändern"])
        #expect(b.apply(hook(.sessionEnd)).released == ["r4"])
        #expect(b.sessions.isEmpty)
    }

    @Test func listAnsweredInTheTerminal() {
        let clock = Clock(), b = book(clock)
        _ = b.apply(hook(.permissionRequest, tool: "Bash", preview: "make", hold: true))
        // Liste von vor dem Hook (Wettlauf): löscht nichts.
        #expect(b.apply(list: [agent(.busy)], taken: clock.now.addingTimeInterval(-5), alive: { _ in true }).released.isEmpty)
        #expect(b.attention.count == 1)
        clock.advance(5)
        #expect(b.apply(list: [agent(.waiting, wait: "permission prompt")], taken: clock.now, alive: { _ in true }).released.isEmpty)
        #expect(b.apply(list: [agent(.busy)], taken: clock.now, alive: { _ in true }).released == ["r1"])
        #expect(b.attention.isEmpty)
    }

    @Test func questionsAndSubagents() throws {
        let clock = Clock(), b = book(clock)
        var e = hook(.permissionRequest, tool: "AskUserQuestion", hold: true)
        e.questions = [Self.question]
        e.toolInput = .object(["questions": .array([])])
        let item = try #require(b.apply(e).added.first)
        #expect(item.kind == .question && item.answers == [.option(0, "SQLite"), .option(1, "Postgres")])
        #expect(item.title == "Claude in shop fragt: Welche Datenbank?")
        #expect(item.modelLine == "Claude in \"shop\" asks: \"Welche Datenbank?\" (answers: 1 = \"SQLite\", 2 = \"Postgres\")")
        guard case .success(let prepared) = b.prepareAnswer(item.id, .option(1, "Postgres")) else { Issue.record("keine Antwort"); return }
        #expect(prepared.reply.contains(#""answers":{"Welche Datenbank?":"Postgres"}"#))
        #expect(b.prepareAnswer(item.id, .option(5, "x")) == .failure(.wrongAnswer))
        // Mehrfachauswahl: nur hinführen.
        e.questions = [.init(question: "Welche?", options: ["a", "b"], multiSelect: true)]
        let multi = try #require(b.apply(e).added.first)
        #expect(multi.answers.isEmpty && multi.modelLine.hasSuffix("(cannot be answered from Lotse; jump there)"))
        #expect(b.prepareAnswer(multi.id, .option(0, "a")) == .failure(.notAnswerable))
        // Subagent: wird angezeigt, aber nie gehalten.
        let sub = b.apply(hook(.permissionRequest, "s2", tool: "Bash", preview: "ls", agent: "a1"))
        #expect(sub.hold == nil && sub.added.first?.answers.isEmpty == true)
    }

    @Test func hookGoneOnlyLeadsThere() throws {
        let b = book(Clock())
        let item = try #require(b.apply(hook(.permissionRequest, tool: "Bash", preview: "make", hold: true)).added.first)
        _ = b.requestGone("r1")
        let after = try #require(b.attention.first)
        #expect(after.id == item.id && after.answers.isEmpty)
        #expect(b.prepareAnswer(item.id, .allow) == .failure(.notAnswerable))
    }

    @Test func doneAndErrors() throws {
        let clock = Clock(), b = book(clock)
        _ = b.apply(hook(.userPromptSubmit))
        let done = try #require(b.apply(hook(.stop, message: "Fertig.\nAlle Tests grün.")).added.first)
        #expect(done.kind == .done && done.detail == "Fertig. Alle Tests grün." && done.title == "Claude in shop ist fertig")
        // Stop eines Subagenten ist nicht „fertig“.
        #expect(b.apply(hook(.stop, "s2", agent: "a1")).added.isEmpty)
        // Gesehen nach dem Sprung.
        _ = b.seen(session: "s1")
        #expect(b.attention.isEmpty)
        let failure = try #require(b.apply({ var e = hook(.stopFailure); e.error = "rate_limit"; return e }()).added.first)
        #expect(failure.kind == .error && failure.modelLine == "Claude in \"shop\" stopped with an error: \"rate_limit\"")
        // Der nächste Prompt räumt auf.
        _ = b.apply(hook(.userPromptSubmit))
        #expect(b.attention.isEmpty)
    }

    /// Ohne Hooks: die Liste allein liefert „wartet“ (ohne Antworten) und „fertig“.
    @Test func listOnly() throws {
        let clock = Clock(), b = book(clock)
        _ = b.apply(list: [agent(.busy)], taken: clock.now, alive: { _ in true })
        let wait = try #require(b.apply(list: [agent(.waiting, wait: "input needed")], taken: clock.now, alive: { _ in true }).added.first)
        #expect(wait.kind == .question && wait.fromListOnly && wait.answers.isEmpty && wait.title == "Claude in shop hat eine Frage")
        #expect(b.prepareAnswer(wait.id, .allow) == .failure(.notOpen))
        // Abgehakt: bleibt weg, solange die Liste weiter wartet.
        _ = b.dismiss(wait.id)
        #expect(b.apply(list: [agent(.waiting, wait: "input needed")], taken: clock.now, alive: { _ in true }).added.isEmpty)
        _ = b.apply(list: [agent(.busy)], taken: clock.now, alive: { _ in true })
        let done = try #require(b.apply(list: [agent(.idle)], taken: clock.now, alive: { _ in true }).added.first)
        #expect(done.kind == .done && done.detail == nil)
        // Name aus der Liste, Ort aus dem Ordner.
        #expect(b.sessions.first?.name == "Checkout reparieren" && done.place == "shop")
    }

    @Test func dismissReleasesAndHides() throws {
        let b = book(Clock())
        let item = try #require(b.apply(hook(.permissionRequest, tool: "Bash", preview: "make", hold: true)).added.first)
        #expect(b.dismiss(item.id).released == ["r1"])
        #expect(b.attention.isEmpty)
        // Die Liste wartet noch (das Terminal fragt weiter): kein Ersatz-Eintrag.
        #expect(b.apply(list: [agent(.waiting, wait: "permission prompt")], taken: Date.distantFuture, alive: { _ in true }).added.isEmpty)
    }

    @Test func orderWaitingFirstOldestFirst() {
        let clock = Clock(), b = book(clock)
        _ = b.apply(hook(.stop, "d1"))
        clock.advance(1)
        _ = b.apply(hook(.permissionRequest, "p1", tool: "Bash", preview: "a", hold: true))
        clock.advance(1)
        _ = b.apply({ var e = hook(.stopFailure, "e1"); e.error = "x"; return e }())
        clock.advance(1)
        _ = b.apply(hook(.permissionRequest, "p2", tool: "Bash", preview: "b", hold: true))
        _ = b.addNotice("Build auf main ist rot")
        #expect(b.attention.map(\.session) == ["p1", "p2", "e1", "d1", ""])
        #expect(b.attention.last?.title == "Build auf main ist rot")
    }

    @Test func endedProcessesDisappear() {
        let clock = Clock(), b = book(clock)
        _ = b.apply(list: [agent(.busy, id: "a", pid: 100), agent(.idle, id: "b", pid: 200)], taken: clock.now, alive: { _ in true })
        // Fehlt in der Liste und der Prozess lebt nicht mehr: weg. Lebt er noch (Liste kurz unvollständig): bleibt.
        _ = b.apply(list: [], taken: clock.now, alive: { $0 == 200 })
        #expect(b.sessions.map(\.id) == ["b"])
        _ = b.prune(alive: { _ in false })
        #expect(b.sessions.isEmpty)
    }

    @Test func foreignTextIsCleaned() throws {
        let b = book(Clock())
        let e = hook(.permissionRequest, tool: "Bash", preview: "echo `x`\u{202E}\nrm", hold: true, cwd: "/Users/sam/böse\nZeile")
        let item = try #require(b.apply(e).added.first)
        #expect(!item.title.contains("\n") && !item.title.contains("\u{202E}"))
        #expect(item.title == "Claude in böse Zeile will `echo 'x' rm` ausführen")
    }

    @Test func noticesForNewItems() throws {
        let b = book(Clock())
        let ask = try #require(b.apply(hook(.permissionRequest, tool: "Bash", preview: "make", hold: true)).added.first)
        #expect(Leitstelle.notice(for: ask, options: .init()) == Notice.Draft(source: "claude", title: "", text: "Claude in shop will `make` ausführen", priority: 4))
        #expect(Leitstelle.notice(for: ask, options: .init(waiting: false, done: true)) == nil)
        let done = try #require(b.apply(hook(.stop, "s9")).added.first)
        #expect(Leitstelle.notice(for: done, options: .init())?.priority == 3)
    }
}

/// Die Leitstelle über dem Buch: gehaltene Hooks bekommen `{}`, sobald die Sitzung weiterläuft, abgehakt wird oder Lotse endet.
@Suite(.serialized) struct LeitstelleTests {
    @Test func holdsAndReleases() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("lt-" + UUID().uuidString.prefix(8))
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("notify.sock")
        let notices = Box<[Notice.Draft]>([])
        let changes = Box(0)
        let center = Leitstelle(home: dir, fetch: { Data("[]".utf8) }, alive: { _ in true }, holdSeconds: 600,
                                onChanged: { changes.mutate { $0 += 1 } }, onNotice: { d in notices.mutate { $0.append(d) } })
        center.apply(enabled: true, agents: .init())
        defer { center.stop() }
        let server = NoticeSocketServer(path: path, onNotice: nil, onClaude: { e, r in center.receive(e, responder: r) })
        try server.start()
        defer { server.stop() }

        func ask(_ preview: String) -> Box<String?> {
            let answer = Box<String?>(nil)
            let e = ClaudeHookEvent(event: .permissionRequest, sessionID: "s1", cwd: "/Users/sam/dev/shop", toolName: "Bash", preview: preview, hold: true)
            Thread { let a = NoticeSocketClient.request(e.line, path: path, timeout: 5); answer.mutate { $0 = a } }.start()
            return answer
        }
        func wait(_ ok: () -> Bool) { for _ in 0..<150 where !ok() { Thread.sleep(forTimeInterval: 0.02) } }

        // Antwort des Nutzers kommt beim Hook an.
        let first = ask("make")
        wait { center.holding == 1 }
        let item = try #require(center.book.attention.first)
        #expect(notices.value.map(\.text) == ["Claude in shop will `make` ausführen"])
        #expect(center.answer(item.id, .deny) == nil)
        wait { first.value != nil }
        #expect(first.value == ClaudeHookReply.permission(allow: false))
        #expect(center.answer(item.id, .allow) == .notOpen)

        // Sitzung läuft weiter (Terminal war schneller): `{}`.
        let second = ask("make test")
        wait { center.holding == 1 }
        center.receive(ClaudeHookEvent(event: .postToolUse, sessionID: "s1", toolName: "Bash", preview: "make test"), responder: nil)
        wait { second.value != nil }
        #expect(second.value == "{}" && center.holding == 0)

        // Lotse endet: alle frei.
        let third = ask("rm -rf build")
        wait { center.holding == 1 }
        center.stop()
        wait { third.value != nil }
        #expect(third.value == "{}")
        #expect(changes.value > 0)
    }

    /// Abgeschaltet: jeder gehaltene Hook bekommt sofort `{}`.
    @Test func disabledReleasesAtOnce() {
        let center = Leitstelle(home: URL(fileURLWithPath: "/nirgends"), fetch: { nil }, onChanged: {}, onNotice: { _ in })
        center.apply(enabled: false, agents: .init())
        center.receive(ClaudeHookEvent(event: .stop, sessionID: "s1"), responder: nil)
        #expect(center.book.sessions.isEmpty)
    }

    /// Ohne Hook: der Ort kommt aus der Umgebung des claude-Prozesses.
    @Test func locationWithoutHooks() async {
        let center = Leitstelle(home: URL(fileURLWithPath: "/nirgends"), fetch: { Data(ClaudeAgentsTests.list.utf8) }, alive: { _ in true },
                                onChanged: {}, onNotice: { _ in })
        await center.refreshNow()
        let l = center.location(session: "f0cbe1c6-1", environment: { $0 == 74181 ? ["TMUX": "/tmp/s,1,0", "TMUX_PANE": "%7"] : nil },
                                tty: { _ in "/dev/ttys021" })
        #expect(l == SessionLocation(pid: 74181, tty: "/dev/ttys021", tmuxSocket: "/tmp/s", tmuxPane: "%7"))
        #expect(center.location(session: "q-3") == nil)  // ohne PID
    }

    @Test func listFromTheFeed() async {
        let center = Leitstelle(home: URL(fileURLWithPath: "/nirgends"), fetch: { Data(ClaudeAgentsTests.list.utf8) }, alive: { _ in true },
                                onChanged: {}, onNotice: { _ in })
        await center.refreshNow()
        #expect(center.book.sessions.map(\.id).sorted() == ["ed59eccc-2", "f0cbe1c6-1", "q-3"])
        #expect(center.book.attention.map(\.kind) == [.permission, .question])
    }
}
