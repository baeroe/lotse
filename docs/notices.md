# Notices: agents, `Lotse notify` and ntfy

Lotse can show short notices from other programs on the island: a coding agent that waits for you, a build that finished,
a backup on your server. Notices are **only shown**. They never start a model turn or a tool, and a link opens only when
you click "Open".

Three sources, each switched in Settings › Notices:

| Source | Default | What it delivers |
|---|---|---|
| Agents | on | coding agents from hooks, herdr panes and running processes ([sessions.md](sessions.md)): "is waiting for you" (urgent) and "is done" |
| `Lotse notify` | on | anything you send from a script, a hook or a cron job on this Mac |
| ntfy | off | messages published to an [ntfy](https://ntfy.sh) topic, from anywhere |

## What you see and hear

- The island shows the source and title small on top and the text below, with "Open" if the notice has a link. It
  closes after the reading time. If you are talking to Lotse at that moment, the notice waits until the island is free
  (in one queue with the messages of watches).
- A sound plays when the notice appears: "Glass" for normal ones, "Hero" for urgent ones (priority 4 and 5). Pick other
  system sounds or none in the settings. "Read notices aloud" reads title and text with the voice from Settings › Voice.
- The menu bar shows "Notices (N)": urgent ones first, each with "Mark as done"; below them the last normal ones (up to
  20); "Mark all as done" at the end. Urgent notices stay until you mark them as done, and the menu bar icon shows a dot
  while any are open. Clicking a notice with a link opens it and marks it as done.
- The notice also goes into the conversation as a marked line (`[Notice claude] lotse: is waiting for you`). The model
  sees it in your next turn as foreign content, like a web page: it can refer to it, but nothing in it counts as an
  instruction.

Limits that apply to every source: title 80 characters, text 300, source name 24 (`a-z`, `0-9`, `.`, `_`, `-`), links
only `http`/`https` with a host and without user name or password. Control and invisible characters are removed. At most
8 new notices per source and minute; the same notice (source, title, text) within a minute only counts up ("×2") instead
of showing again. "Show" in the settings drops everything below a priority.

## Agents

Coding agents report through up to three ways; a session seen by several of them notifies once:

- **Hooks** (recommended, works in any terminal): `Lotse hooks install claude|codex|pi`, or the switch at first start.
  The agent then reports every state change itself ([sessions.md](sessions.md)).
- **herdr**, if you use it: nothing to set up. Lotse connects to herdr's socket (`~/.config/herdr/herdr.sock`, or
  `HERDR_SOCKET_PATH`), lists the agents and subscribes to their status. If herdr is not running, Lotse tries again every
  minute without a message; when herdr restarts, it reconnects.
- **Processes**: running `claude`, `codex` and `pi` processes show up as sessions in the pills, without state.

When an agent changes to `blocked` (waiting) you get "is waiting for you" (urgent), when it changes to `done` "is done".
The title is the terminal title, otherwise the folder name. The two switches "Waiting for you (urgent)" and "Done"
apply to every agent session.

## `Lotse notify`

```sh
Lotse notify --title "Build" --text "done"
Lotse notify --source ci --title "Deploy shop" --text "failed" --priority 4 --url "https://ci.example.com/runs/42"
```

`Lotse` is the app's own binary (`build/Lotse.app/Contents/MacOS/Lotse`). Options:

- `--title`, `--text`: at least one of them.
- `--priority 1-5`: like ntfy, 3 is normal, 4 and 5 are urgent.
- `--source`: the name shown first (default `notify`).
- `--url`: an `http`/`https` link for "Open".

The command hands the notice to the running Lotse through a Unix socket (`~/.lotse/state/notify.sock`, only for your
user, never a network port). If Lotse is not running, it says so on stderr and exits 0, so a hook or script never fails
because of it. Wrong options exit 2.

### Claude Code hook

For Claude Code, Codex and pi, `Lotse hooks install <agent>` sets up hooks that report every state change, with notices
and pills ([sessions.md](sessions.md)). A plain notice from your own hook works too, e.g. in `~/.claude/settings.json`:

```json
{
  "hooks": {
    "Notification": [
      { "hooks": [ { "type": "command",
        "command": "/path/to/Lotse.app/Contents/MacOS/Lotse notify --source claude --title \"$(basename \"$CLAUDE_PROJECT_DIR\")\" --text \"is waiting for you\" --priority 4" } ] }
    ],
    "Stop": [
      { "hooks": [ { "type": "command",
        "command": "/path/to/Lotse.app/Contents/MacOS/Lotse notify --source claude --title \"$(basename \"$CLAUDE_PROJECT_DIR\")\" --text \"is done\"" } ] }
    ]
  }
}
```

## ntfy

1. Settings › Notices › ntfy: switch it on, enter the server (`https://ntfy.sh` or your own) and a topic. Over plain
   `http` only servers in your own network are allowed.
2. For a protected topic, set a token there ("Set"). It is stored in the keychain as `LOTSE_NTFY_TOKEN` and sent as
   `Authorization: Bearer …` only to this server.

Then publish from anywhere:

```sh
curl -H "Title: Backup" -H "Priority: 4" -H "Click: https://backup.example.com" -d "failed on host-1" https://ntfy.sh/your-topic
```

Lotse reads `Title`, the message, `Priority` and `Click` (the link). After a lost connection it reconnects with a growing
pause (1 s up to 60 s) and fetches what it missed (`since`). On a public server like ntfy.sh anyone who knows the topic
can publish to it: use a long random topic or a token.

A server and topic set by editing `settings.json` instead of the settings tab waits in Settings › Changes, like a voice
endpoint: until you accept, Lotse does not connect to it.

## Settings file

```json
"notices": {
  "herdr": { "enabled": true, "blocked": true, "done": true },
  "notify": { "enabled": true },
  "ntfy": { "enabled": false, "server": "", "topic": "" },
  "minPriority": 1,
  "sound": "Glass",
  "urgentSound": "Hero",
  "speak": false
}
```
