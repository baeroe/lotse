# Agent sessions: herdr, hooks and running processes

Lotse keeps a list of the coding agents running on this Mac (Claude Code, Codex, pi) with what each is doing: **waiting**
for you, **working**, **done**, **ready** or **unknown**. The list feeds the notices "is waiting for you" and "is done"
(see [notices.md](notices.md)), the `sessions` tool ("What are my agents doing?") and the pills below the island while
you hold the push-to-talk key. Sessions are **only shown**: Lotse never types into a terminal or starts a model turn for them.

Three sources fill the list; one agent seen by several of them is one session.

| Source | Set up | What Lotse learns |
|---|---|---|
| herdr | nothing (Settings › Notices › "Agents in herdr") | every agent in a herdr pane with its status and terminal title |
| Hooks | `Lotse hooks install <agent>` or the button in Settings › Notices | exact state changes of agents outside herdr (and inside) |
| Processes | nothing ("Detect running agents", on by default) | that `claude`, `codex` or `pi` runs, and in which folder; state unknown |

Order everywhere: waiting first, then working, done, ready, unknown; newest change first within each group.

## Pills

Hold the push-to-talk key and the island shows one pill per session below the face: the agent's sign, the short name
(terminal title or folder, at most 18 characters) and the state as a colour. Waiting sessions come first and glow in
amber, then working ones; finished ones are pale. At most six, then "+N". When you let go, the pills go with the
recording; without sessions nothing appears.

![Pills while holding the push-to-talk key: one agent waits, one works, one is done](screenshots/island-pills.png)

- **Tap** the key briefly without speaking: the pills stay for 3 seconds while the island is idle.
- **Click** a pill to jump there: Lotse focuses the herdr pane (`pane.focus`) and brings the terminal app in front, the
  first regular app among the agent's parent processes (for a herdr pane without a known process: herdr's). A click
  while you hold the key discards the recording. Lotse never types into the terminal.
- Switch them off in Settings › Notices › "Pills above push-to-talk".

The first time Lotse starts with a new `~/.lotse` and finds Claude Code, Codex or pi (their folder in your home or the
command in your login shell's `PATH`), it shows the step "Agents": herdr works right away, and a switch per agent sets
up or removes its hooks. "Done" shows the pills once with a hint. Later, the same switches are in Settings › Notices.

## herdr

Lotse lists the agents over herdr's socket and subscribes to their status (same connection as for notices). herdr's
`blocked` is "waiting", `idle` is "ready". A pane that closes leaves the list; if herdr stops, all its sessions go.

## Hooks: `Lotse session`

The hooks call one command, which talks to Lotse over the same Unix socket as `Lotse notify`
(`~/.lotse/state/notify.sock`, only your user):

```
Lotse session --agent <name> --state working|waiting|done|idle|ended [--id <id>] [--name <text>] [--cwd <folder>]
              [--pid <process id>] [--pane <herdr pane>] [--hook-input]
```

- `--hook-input` reads the hook's JSON from stdin and takes `session_id` and `cwd` from it.
- Without `--id` the id is `pid-<pid>`. With `--pid` Lotse removes the session as soon as that process ends; without it
  after 6 hours without news. `ended` removes it at once.
- Inside herdr (`HERDR_ENV=1`) the pane comes from `HERDR_PANE_ID`, so the hook and herdr show one session.
- Limits: agent 1–24 characters `a-z 0-9 . _ -`, id 1–128 `A-Z a-z 0-9 . _ : -`, name 200 and folder 1000 characters
  (shown cut to 60 and 300, control and invisible characters removed).
- It prints nothing on stdout and exits 0 when Lotse is not running or turned the message down; only a wrong call exits
  with 2. Settings › Notices › "Accept agent hooks" turns the messages off.

A change to "waiting" or "done" makes a notice, once: if herdr and a hook report the same wait, you see one notice.

## `Lotse hooks install|uninstall|status [<agent>]`

Lotse writes the hooks for you. Before every change it copies the old file to
`~/.lotse/backups/hooks/<agent>-<date>-<file>`; installing twice changes nothing; Lotse's own entries end with the comment
`# lotse-session-hook` (pi: first line `// lotse-session-hook`), and `uninstall` removes only those. A file that is not
valid JSON (or, for pi, a foreign file of the same name) is never touched; `status` says so. If the file is a symlink
(dotfiles), the link stays and its target is changed. The hooks call the Lotse binary that installed them; if Lotse moves,
`status` shows "outdated" and `install` replaces them.

Every hook command looks like this (POSIX `sh`, `$PPID` is the agent itself):

```
[ -x '/…/Lotse.app/Contents/MacOS/Lotse' ] && '/…/Lotse.app/Contents/MacOS/Lotse' session --agent claude --state done --pid "$PPID" --hook-input >/dev/null 2>&1 || true # lotse-session-hook
```

It never fails and never prints: for Claude Code and Codex exit code 2 would mean "keep working" on `Stop`.

### Claude Code: `~/.claude/settings.json`

Added under `hooks`, next to whatever is there (herdr, rtk, your own), each with `"timeout": 10`:

| Event | Matcher | State |
|---|---|---|
| `SessionStart` | – | idle |
| `UserPromptSubmit` | – | working |
| `PostToolUse` | – | working (back from waiting after you allowed a tool) |
| `Notification` | `permission_prompt\|elicitation_dialog` | waiting |
| `Stop` | – | done |
| `SessionEnd` | – | ended |

The file is written back with sorted keys (the backup keeps your original).

### Codex: `~/.codex/hooks.json`

Same format and events, with `PermissionRequest` instead of `Notification` for "waiting". Lotse does not use `notify` in
`config.toml`: it takes only one program (an existing one would have to go) and reports only "turn complete". Codex asks
once in `/hooks` whether to trust new hooks. If `config.toml` has `hooks = false` under `[features]`, `status` says so;
Lotse does not edit `config.toml`.

### pi: `~/.pi/agent/extensions/lotse-session.ts`

A small extension that pi loads by itself. It calls Lotse with `execFile` (no shell) in order: `session_start` in the TUI
→ idle (or working), `agent_start` → working, `agent_settled` → done, `session_shutdown` → ended. Headless modes (`-p`,
`--mode rpc|json`) report nothing.

## Running processes

Every 30 seconds Lotse lists your processes (libproc and `sysctl`, no shell, no `ps`) and picks out interactive agents:
a command named `claude`, `codex` or `pi` (or Claude Code's versioned binary, or `node`/`bun` running Codex or pi).
Headless runs (`claude -p`, `codex exec`, `pi --mode rpc`), helpers (`claude daemon`, `claude bg-…`, `codex mcp-server`)
and agents started by the same agent are left out. A process shows up as "unknown" with its folder, until a hook or
herdr knows more; one in a herdr pane with the same agent and folder joins that pane's session.
