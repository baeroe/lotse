# Notices: Claude Code, `Lotse notify` and ntfy

Lotse can show short notices from other programs on the island: a Claude Code session that waits for you, a build that finished,
a backup on your server. Notices are **only shown**. They never start a model turn or a tool, and a link opens only when
you click "Open".

Three sources, each switched in Settings › Notices:

| Source | Default | What it delivers |
|---|---|---|
| Claude Code | on | sessions that wait for a permission or an answer, stopped with an error (urgent) or are done ([sessions.md](sessions.md)) |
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

## Claude Code

Lotse follows your Claude Code sessions ([sessions.md](sessions.md)). A new permission, question or error is an urgent
notice with the entry's text ("Claude in shop wants to run `npm test`"), a finished session a normal one. The switches
"Waiting for you (urgent)" and "Done" turn them off; the entries stay in "Needs you" either way.

## Which notices need you

With a local model, Lotse also sorts notices from `Lotse notify` and ntfy in the background, like a watch: the model
reads the notice (as foreign content) and may use read-only tools, then reports whether you should act on it soon. If
so, the notice also lands in "Needs you" as one line, until you dismiss it. This never runs during your own turn and not
with a cloud model; the notice itself shows as always.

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

`Lotse hooks install claude` sets up hooks that report what each session needs and carry your answers back
([sessions.md](sessions.md)). A plain notice from your own hook works too, e.g. in `~/.claude/settings.json`:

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
  "agents": { "waiting": true, "done": true },
  "notify": { "enabled": true },
  "ntfy": { "enabled": false, "server": "", "topic": "" },
  "minPriority": 1,
  "sound": "Glass",
  "urgentSound": "Hero",
  "speak": false
}
```

Claude Code itself lives under `sessions`:

```json
"sessions": {
  "enabled": true,
  "list": true,
  "listKey": { "keyCode": 0, "modifiers": 786432 }
}
```

`listKey` is the shortcut for the panel (⌃⌥A); `null` turns it off. Older files with `notices.herdr` or `sessions.pills`
load as before (`herdr.blocked`/`done` become `agents.waiting`/`done`).
