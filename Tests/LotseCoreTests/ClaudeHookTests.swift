import Foundation
import Testing
@testable import LotseCore

/// Hook-Eingaben wie im Probelauf mit Claude Code 2.1.352 (Design-Nachtrag Leitstelle, Abschnitt 0), mit Demo-Pfaden.
@Suite struct ClaudeHookTests {
    static let bash = #"""
        {"session_id":"2542fa3c-e089-4dcc-a2e1-13c7fb0c6b70","cwd":"/Users/sam/dev/shop","prompt_id":"9fa9","permission_mode":"default",
         "hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"rm -rf build","description":"Clean"},
         "permission_suggestions":[{"type":"addRules"}]}
        """#

    static let question = #"""
        {"session_id":"s2","cwd":"/Users/sam/dev/shop","hook_event_name":"PermissionRequest","tool_name":"AskUserQuestion",
         "tool_input":{"questions":[{"question":"Which fruit?","header":"Fruit","options":[{"label":"Apple","description":"red"},
         {"label":"Pear","description":"green"}],"multiSelect":false}]}}
        """#

    static let tmux = ["TMUX": "/private/tmp/tmux-501/default,4059,0", "TMUX_PANE": "%3", "TERM_PROGRAM": "tmux",
                       "CLAUDE_CODE_ENTRYPOINT": "cli", "CLAUDE_CODE_SESSION_ATTENDED": "1"]

    func event(_ name: ClaudeHookEvent.Name, _ json: String, env: [String: String] = tmux) -> ClaudeHookEvent? {
        ClaudeHookEvent.fromHook(name, input: Data(json.utf8), environment: env, ppid: 4242, tty: { $0 == 4242 ? "/dev/ttys035" : nil })
    }

    @Test func permissionRequestFromTheHook() throws {
        let e = try #require(event(.permissionRequest, Self.bash))
        #expect(e.sessionID == "2542fa3c-e089-4dcc-a2e1-13c7fb0c6b70" && e.cwd == "/Users/sam/dev/shop")
        #expect(e.toolName == "Bash" && e.preview == "rm -rf build" && e.questions.isEmpty && e.toolInput == nil)
        #expect(e.hold && !e.isQuestion)
        #expect(e.location == SessionLocation(pid: 4242, tty: "/dev/ttys035", tmuxSocket: "/private/tmp/tmux-501/default", tmuxPane: "%3",
                                              termProgram: "tmux"))
    }

    @Test func questionKeepsTheInputForTheAnswer() throws {
        let e = try #require(event(.permissionRequest, Self.question))
        #expect(e.isQuestion && e.questions == [.init(question: "Which fruit?", header: "Fruit", options: ["Apple", "Pear"])])
        let input = try #require(e.toolInput)
        let reply = try #require(ClaudeHookReply.answer(toolInput: input, question: "Which fruit?", label: "Pear"))
        let out = try #require(JSONValue.parse(Data(reply.utf8)).objectValue?["hookSpecificOutput"]?.objectValue)
        #expect(out["hookEventName"] == .string("PermissionRequest"))
        let decision = try #require(out["decision"]?.objectValue)
        #expect(decision["behavior"] == .string("allow"))
        let updated = try #require(decision["updatedInput"]?.objectValue)
        #expect(updated["answers"] == .object(["Which fruit?": .string("Pear")]))
        #expect(updated["questions"] == input.objectValue?["questions"])
    }

    @Test func subagentsAndHeadlessRuns() throws {
        // Subagent: melden, aber nie halten (sein Dialog erscheint erst nach dem Hook).
        let sub = try #require(event(.permissionRequest, Self.bash.replacingOccurrences(of: #""prompt_id""#, with: #""agent_id":"ad820c92","prompt_id""#)))
        #expect(sub.agentID == "ad820c92" && !sub.hold)
        // Kopflos (`claude -p`, SDK): gar nicht.
        #expect(event(.permissionRequest, Self.bash, env: ["CLAUDE_CODE_ENTRYPOINT": "sdk-cli", "CLAUDE_CODE_SESSION_ATTENDED": "0"]) == nil)
        #expect(event(.stop, Self.bash, env: ["CLAUDE_CODE_SESSION_ATTENDED": "0"]) == nil)
        // Kaputt oder fremde Kennung: nichts.
        #expect(event(.stop, "kaputt") == nil)
        #expect(event(.stop, #"{"session_id":"a b"}"#) == nil)
        // Nur PermissionRequest hält.
        #expect(event(.stop, Self.bash)?.hold == false)
    }

    @Test func longTextsAreCut() throws {
        let long = String(repeating: "x", count: 5000)
        let e = try #require(event(.stop, #"{"session_id":"s","last_assistant_message":"\#(long)","tool_input":{"command":"\#(long)"}}"#))
        #expect(e.message?.count == ClaudeHookEvent.maxMessage && e.preview?.count == ClaudeHookEvent.maxPreview)
    }

    @Test func replies() {
        #expect(ClaudeHookReply.permission(allow: true) == #"{"hookSpecificOutput":{"decision":{"behavior":"allow"},"hookEventName":"PermissionRequest"}}"#)
        #expect(ClaudeHookReply.permission(allow: false).contains(#""behavior":"deny""#))
        #expect(ClaudeHookCommand.isDecision(ClaudeHookReply.permission(allow: false)))
        #expect(!ClaudeHookCommand.isDecision("{}"))
        #expect(!ClaudeHookCommand.isDecision(#"{"hookSpecificOutput":{"hookEventName":"PreToolUse","decision":{"behavior":"allow"}}}"#))
        #expect(!ClaudeHookCommand.isDecision(#"{"ok":true}"#))
    }

    /// Der Befehl im Hook: Exit 0 immer, stdout nur `{}` oder die Antwort von Lotse.
    @Test func hookCommand() {
        func run(_ event: String, _ stdin: String, env: [String: String] = Self.tmux, answer: String?) -> (NotifyCommand.Output, [Int]) {
            var timeouts: [Int] = []
            let out = ClaudeHookCommand.run(["claude", "--event", event], stdin: { Data(stdin.utf8) }, environment: env, ppid: 4242,
                                            tty: { _ in nil }) { _, t in timeouts.append(t); return answer }
            return (out, timeouts)
        }
        let allow = ClaudeHookReply.permission(allow: true)
        // Lotse antwortet: genau das auf stdout; gewartet wird bis zur Haltezeit plus Puffer.
        let (a, ta) = run("PermissionRequest", Self.bash, answer: allow)
        #expect(a.stdout == allow + "\n" && a.code == 0 && ta == [ClaudeHookCommand.readTimeout])
        // Lotse läuft nicht oder gibt frei: `{}`.
        #expect(run("PermissionRequest", Self.bash, answer: nil).0.stdout == "{}\n")
        #expect(run("PermissionRequest", Self.bash, answer: "{}").0.stdout == "{}\n")
        // Unsinn von der Gegenstelle geht nie an Claude Code.
        #expect(run("PermissionRequest", Self.bash, answer: #"{"ok":true}"#).0.stdout == "{}\n")
        // Andere Ereignisse: nichts auf stdout, kurzes Zeitlimit.
        let (s, ts) = run("Stop", Self.bash, answer: #"{"ok":true}"#)
        #expect(s.stdout.isEmpty && ts == [3])
        // Kopflos: nicht einmal gesendet.
        let (h, th) = run("PermissionRequest", Self.bash, env: ["CLAUDE_CODE_ENTRYPOINT": "sdk-cli"], answer: allow)
        #expect(h.stdout == "{}\n" && th.isEmpty)
        // Falscher Aufruf: Exit 0, Hinweis auf stderr.
        let bad = ClaudeHookCommand.run(["codex"], stdin: { Data() }, environment: [:], ppid: 1, tty: { _ in nil }) { _, _ in nil }
        #expect(bad.code == 0 && bad.stdout.isEmpty && !bad.stderr.isEmpty)
    }
}

@Suite struct ClaudeAgentsTests {
    static let list = #"""
        [{"cwd":"/Users/sam/dev/shop","kind":"interactive","name":"shop","pid":74181,"sessionId":"f0cbe1c6-1","startedAt":1797607800000,
          "status":"waiting","waitingFor":"permission prompt"},
         {"cwd":"/Users/sam/dev/bill","kind":"interactive","pid":74200,"sessionId":"ed59eccc-2","status":"busy","waitingFor":"egal"},
         {"cwd":"/x","kind":"background","pid":1,"sessionId":"bg-1","status":"busy"},
         {"cwd":"/y","kind":"interactive","sessionId":"a b","status":"idle"},
         {"kind":"interactive","sessionId":"q-3","status":"waiting","waitingFor":"input needed","pid":-4}]
        """#

    @Test func parsesOnlyInteractiveSessions() throws {
        let list = try #require(ClaudeAgents.parse(Data(Self.list.utf8)))
        #expect(list.map(\.sessionID) == ["f0cbe1c6-1", "ed59eccc-2", "q-3"])
        #expect(list[0] == ClaudeAgent(sessionID: "f0cbe1c6-1", pid: 74181, status: .waiting, waitingFor: "permission prompt", name: "shop",
                                       cwd: "/Users/sam/dev/shop", startedAt: Date(timeIntervalSince1970: 1_797_607_800)))
        #expect(list[0].waitKind == .permission && list[1].waitKind == nil && list[1].waitingFor == nil)
        #expect(list[2].waitKind == .question && list[2].pid == nil)
        #expect(ClaudeAgents.parse(Data("{}".utf8)) == nil)
        #expect(ClaudeAgents.parse(Data("[]".utf8)) == [])
    }

    @Test func locatesClaude() {
        let home = URL(fileURLWithPath: "/Users/sam")
        #expect(ClaudeAgents.locate(path: "/usr/bin:/opt/x", home: home, isExecutable: { $0 == "/opt/x/claude" }) == "/opt/x/claude")
        #expect(ClaudeAgents.locate(path: "/usr/bin", home: home, isExecutable: { $0 == "/Users/sam/.local/bin/claude" }) == "/Users/sam/.local/bin/claude")
        #expect(ClaudeAgents.locate(path: "relativ:bin", home: home, isExecutable: { !$0.hasPrefix("/") || $0.hasPrefix("bin") }) == nil)
        #expect(ClaudeAgents.locate(path: nil, home: home, isExecutable: { _ in false }) == nil)
    }

    @Test func feedReportsWithItsStartTime() async {
        let got = Box<[([ClaudeAgent], Date)]>([])
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let feed = ClaudeAgentsFeed(fetch: { Data(Self.list.utf8) }, watchDirectory: nil, now: { t }) { list, taken in got.mutate { $0.append((list, taken)) } }
        await feed.once()
        #expect(got.value.count == 1 && got.value.first?.0.count == 3 && got.value.first?.1 == t)
        // Kaputte Ausgabe: keine Liste (die alte bleibt).
        await ClaudeAgentsFeed(fetch: { Data("nope".utf8) }, watchDirectory: nil) { _, _ in got.mutate { $0.append(([], t)) } }.once()
        #expect(got.value.count == 1)
    }
}

@Suite struct SessionLocationTests {
    @Test func validatesEverything() {
        #expect(SessionLocation.validTTY("/dev/ttys035") && !SessionLocation.validTTY("/dev/ttys") && !SessionLocation.validTTY("/dev/tty1")
                && !SessionLocation.validTTY("/dev/ttys12345") && !SessionLocation.validTTY("/dev/ttys0\"; beep"))
        #expect(SessionLocation.validPane("%0") && !SessionLocation.validPane("0") && !SessionLocation.validPane("%1;x"))
        #expect(SessionLocation.tmuxSocket("/private/tmp/tmux-501/default,4059,0") == "/private/tmp/tmux-501/default")
        #expect(SessionLocation.tmuxSocket("/tmp/a,b/sock,1,2") == "/tmp/a,b/sock")
        #expect(SessionLocation.tmuxSocket("relativ,1,2") == nil && SessionLocation.tmuxSocket("/x") == nil)
        #expect(SessionLocation.tmuxSocket("/tmp/../etc/x,1,2") == nil && SessionLocation.tmuxSocket("/tmp/\u{7}x,1,2") == nil)
        let l = SessionLocation.from(environment: ["TMUX": "/tmp/s,1,0", "TMUX_PANE": "nope", "TERM_PROGRAM": "ghostty",
                                                   "__CFBundleIdentifier": "com.mitchellh.ghostty", "ITERM_SESSION_ID": "w0t1p0:ABC-12"],
                                     pid: 0, tty: "/dev/console")
        #expect(l == SessionLocation(termProgram: "ghostty", bundleID: "com.mitchellh.ghostty", itermSession: "w0t1p0:ABC-12"))
        #expect(SessionLocation.parse(l.json) == l)
        #expect(SessionLocation.parse(.object(["tmux": .string("/tmp/s")])) == nil)  // Socket ohne Pane
        #expect(SessionLocation.parse(.object(["x": .string("1")])) == nil)
    }

    @Test func readsTheEnvironmentOfAProcess() throws {
        var bytes: [UInt8] = [1, 0, 0, 0]
        bytes += Array("/bin/claude".utf8) + [0, 0, 0] + Array("claude".utf8) + [0]
        bytes += Array("TMUX=/tmp/s,1,0".utf8) + [0] + Array("TMUX_PANE=%2".utf8) + [0] + Array("A=b=c".utf8) + [0, 0] + Array("rest".utf8)
        let parsed = try #require(ProcessScan.parseProcArgs(bytes))
        #expect(parsed.argv == ["claude"] && parsed.environment == ["TMUX": "/tmp/s,1,0", "TMUX_PANE": "%2", "A": "b=c"])
        #expect(ProcessScan.environment(of: getpid())?["PATH"] != nil)
        #expect(ProcessScan.environment(of: 0) == nil)
    }
}
