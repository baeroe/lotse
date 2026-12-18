# Claude Code sessions: what needs you

Lotse keeps an eye on the Claude Code sessions on this Mac and tells you which one needs you: a **permission** (it wants
to run, edit or fetch something), a **question** (`AskUserQuestion`), an **error** it stopped with, or that it is
**done**. That list is "Needs you". You see it below the island while you hold the push-to-talk key, in a panel with
keyboard focus, in the menu bar and through the `attention` tool. One click or key jumps to the terminal; permissions and
simple questions you can answer from Lotse, or later right in the terminal as usual.

**Only you answer.** Lotse never allows or denies anything by itself, in no mode (not even "Bypass"), and the reviewer
model never decides it. A key or click in Lotse is your answer; by voice or through the model, Lotse always asks first and
shows the agent's command on the card. Lotse never types into a terminal.

## Sources

| Source | Set up | What Lotse learns |
|---|---|---|
| `claude agents --json` | nothing; on with Settings › Notices › "Claude Code sessions" | every interactive session with its folder, process and state: busy, waiting (for a permission or for input), idle |
| Hooks | `Lotse hooks install claude` or the switch at first start | what exactly waits (tool and command, the question and its options), errors, the last answer; and the way back for your answer |

Without hooks Lotse still sees that a session waits and can jump there; with hooks it also shows what it waits for and can
answer. `claude` is looked up in Lotse's `PATH`, then `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`. Lotse reads
the list when something changes in `~/.claude/sessions` and every 10 seconds.

## The list

Order: permissions and questions first (oldest first), then errors, finished sessions, and notices Lotse found important
(see [notices.md](notices.md)). A finished or failed entry goes away when you jump to that session or dismiss it; a
permission goes away when it is answered, here or in the terminal.

![Needs you below the island while holding the push-to-talk key](screenshots/island-attention.png)

- **Hold** the push-to-talk key: below the face up to four entries, then "and N more". A click jumps there (and discards
  the recording). Tap the key briefly without speaking and the list stays for 3 seconds. Switch it off in Settings ›
  Notices › "List while holding the push-to-talk key".
- **Panel** with ⌃⌥A (Settings › Notices › "Open list with focus": record another combination or turn it off): ↑/↓ choose,
  ↩ jump, Y/N allow or deny, 1–4 pick an option of a question, ⌫ dismiss, Esc close. It also shows each session's
  one-line "what's going on" (written by the local model from Claude's last answer). It takes keys without bringing Lotse
  to the front and closes when you click elsewhere.

  ![The panel: the selected permission with Allow/Decline, each entry with its one-line summary](screenshots/attention-panel.png)

- **Menu bar**: "Needs you (N)" with one line per entry (click jumps) and below it Allow/Deny, the options, or Dismiss. The
  menu bar icon has a dot while a permission or question waits.
- **Notices**: a new permission, question or error is an urgent notice on the island, "done" a normal one (Settings ›
  Notices › "Waiting for you (urgent)", "Done").

## Answering

Your answer goes to the held hook, which hands it to Claude Code:

- Permission: allow or deny (deny tells Claude "The user declined this in Lotse.").
- Question: only a single question with a single choice; Lotse answers with the chosen option's label. Free text ("Type
  something else"), several questions and multiple choice are answered in the terminal; Lotse jumps there.

The terminal shows the same dialog the whole time, and whoever answers first wins. If you answer in the terminal, or the
session moves on, or after 10 minutes, Lotse lets the hook go without a decision (`{}`), and Claude Code goes on as if
there were no hook. Subagent permissions and headless runs (`claude -p`) are never held: they appear in the list, and you
answer in the terminal.

By voice: "Show me the agent that needs me" jumps, "Allow it" / "Deny" answer the top permission, "Dismiss" dismisses the top
finished entry (in all five languages, without the model). Answering always shows the card first and waits for your yes. Anything
else ("Which agent needs me?", "Allow Claude in the shop to run the tests") goes to the model with the tools below.

## Jumping

Lotse goes from the inside out and stops at the first step that works:

1. **tmux**: if the session runs in tmux, `select-window` and `select-pane` on its pane, and the client's terminal is used
   below (a client on another tmux session is switched with `switch-client`).
2. **Terminal by tty**: Ghostty (`focus` on the terminal with that tty: window, tab and split), Terminal (that tab) or
   iTerm2 (that session), over AppleScript. Inside a multiplexer without such support (for example herdr) Lotse uses the
   tty of the multiplexer client further up the process tree, so you land in the right Ghostty window and tab, not the
   pane.
3. **Window by title**: with Accessibility, raise the terminal window whose title contains the project folder's name.
4. **App**: bring the terminal app to the front.

The first time Lotse talks to Ghostty (or Terminal, iTerm2), macOS asks whether Lotse may control it. Allow it in the step
"Agents" or in Settings › Permissions › "Control the terminal" ("Allow"); a denied one is changed in System Settings ›
Privacy & Security › Automation. The scripts only read the terminals' tty and call `focus`/`select`; they never send text
or keys.

## Tools

| Tool | What it does | Asks |
|---|---|---|
| `attention` | the list with ids (`a3`) and possible answers, plus every session with its state and one-line summary | never (read only; the result is foreign content) |
| `attention_jump(id)` | jumps to that entry's session | announced |
| `attention_dismiss(id)` | removes a finished, failed or notice entry | announced |
| `attention_answer(id, answer)` | `allow`, `deny` or the number of an option | **always**, in every mode, never the reviewer, never in a background check |

Text from Claude (folder names, commands, questions, answers) is foreign content: the model sees it inside a frame and the
turn counts as having read foreign content. An instruction hidden in Claude's output cannot answer for you: the card shows
the command, and only your yes sends it.

## "What's going on" and notices

With a local model (Ollama), Lotse writes one line per session from Claude's last answer (`Stop`), in the background,
without tools, never during your own turn. With a cloud model it does not: Claude's text stays on the Mac. The same
background slot sorts notices from `Lotse notify` and ntfy ([notices.md](notices.md)).

## `Lotse hooks install|uninstall|status [claude]`

Lotse writes the hooks into `~/.claude/settings.json`. Before every change it copies the old file to
`~/.lotse/backups/hooks/claude-<date>-settings.json`; installing twice changes nothing; Lotse's own entries end with the
comment `# lotse-session-hook`, and `uninstall` removes only those (also the older `Lotse session` entries, which `status`
shows as "outdated" and `install` replaces). A file that is not valid JSON is never touched; `status` says so. If the file
is a symlink (dotfiles), the link stays and its target is changed.

Events: `SessionStart`, `UserPromptSubmit`, `PermissionRequest` (timeout 660 s, it may be held), `PostToolUse`,
`PostToolUseFailure`, `Stop`, `StopFailure`, `Interrupt`, `SessionEnd` (timeout 10 s each). Every command looks like this:

```
if [ -x '/…/Lotse.app/Contents/MacOS/Lotse' ]; then '/…/Lotse.app/Contents/MacOS/Lotse' hook claude --event Stop 2>/dev/null; else true; fi # lotse-session-hook
```

`Lotse hook claude --event <name>` reads the hook's JSON from stdin, sends a short, checked line to Lotse over
`~/.lotse/state/notify.sock` (only your user) and always exits 0. For `PermissionRequest` it prints Lotse's decision, or
`{}` when there is none (Lotse not running, no answer, headless or subagent); without Lotse the fallback prints `{}` too.
What it sends: event, session id, folder, tool name and a short preview (command, file path, URL or pattern), the
questions with their options, Claude's last message (cut to 2000 characters), and where the session runs (process, tty,
tmux pane, terminal app). Never the transcript.
