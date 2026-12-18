# Write your own tool

A Lotse tool is a folder with a `TOOL.md` and a script. Lotse shows the tool to the model with the arguments you describe; when the
model calls it, Lotse checks the arguments and runs your script directly (no shell in between). Anything the script prints on
stdout is what the model gets back.

Tools live in `~/.lotse/tools/<name>/` (or `$LOTSE_HOME/tools/<name>/`). The fastest start is the button "New Tool…" in Settings › Tools: it
creates a working example (a dice roller without network access) and shows it in Finder.

## Example

`~/.lotse/tools/wikipedia/TOOL.md`:

```markdown
---
name: wikipedia
description: Short summary of a Wikipedia article. Use it when the user asks what something or someone is.
args:
  title: {type: string, description: "Article title, e.g. Bad Tölz", required: true}
  lang: {type: enum, values: [de, en], default: de, description: Wikipedia language}
  sentences:
    type: integer
    description: "How many sentences of the introduction"
    default: 3
    minimum: 1
    maximum: 10
confirm: never
timeout: 15
readonly: true
---
Notes for yourself. The body is not shown to the model.
```

`~/.lotse/tools/wikipedia/run.sh` (must be executable: `chmod +x run.sh`):

```sh
#!/bin/sh
# Arguments arrive twice: as --title … --lang de --sentences 3 and as LOTSE_ARG_TITLE, LOTSE_ARG_LANG, LOTSE_ARG_SENTENCES.
# Never paste a value into a URL or command line yourself: --data-urlencode encodes it; lang is an enum, sentences a checked
# integer, so both are safe in the URL.
exec curl -fsS --get \
  --data "action=query" --data "prop=extracts" --data "exintro=1" --data "explaintext=1" --data "format=json" \
  --data "exsentences=$LOTSE_ARG_SENTENCES" \
  --data-urlencode "titles=$LOTSE_ARG_TITLE" \
  "https://$LOTSE_ARG_LANG.wikipedia.org/w/api.php"
```

After you save the files, Lotse asks you to confirm the new tool (Settings › Changes opens by itself; later via menu bar › "Approve Changes (N)…" or "Review…" in the Tools tab). Until you do, the model does not see it.

## TOOL.md

| Field | Required | Meaning |
|---|---|---|
| `name` | yes | Same as the folder name: `a-z`, `0-9` and single `-` (not at the start or end), at most 64 characters. |
| `description` | yes | What it does and when to use it (up to 1024 characters). The model decides from this text. |
| `args` | no | The arguments, see below. Without `args` the tool takes none. |
| `confirm` | no | `ask` (default): Lotse asks before every run on the level "Normal". `announce`: Lotse says what it is doing. `never`: runs silently. |
| `timeout` | no | Seconds, 1 to 300, default 30. |
| `run` | no | Script file inside the folder, default `run.sh`. |
| `readonly` | no | `true` if the tool changes nothing. Only read-only tools that need no confirmation can run in watch checks, and the guard against invented actions counts calls to other tools as writes. It does not change confirmations. |

Unknown fields make the tool invalid, so typos do not go unnoticed. The Tools tab shows the reason.

### Arguments

Each argument is a small map, written inline (`{type: string, required: true}`) or as an indented block:

| Key | Meaning |
|---|---|
| `type` | `string`, `integer`, `number`, `boolean`, `enum` or `file` |
| `description` | Shown to the model. |
| `required` | `true` if the model must always pass it. |
| `default` | Used when the model leaves it out (not together with `required`). |
| `minimum`, `maximum` | Bounds for `integer` and `number`. |
| `values` | The allowed values of an `enum`, e.g. `[celsius, fahrenheit]`. |

Argument names: lowercase letter first, then letters, digits, `_` or `-`, at most 64 characters. Put values that contain `,` or `:`
in quotes (a quoted value is always text, never a number). `args` is a strict YAML subset: no anchors, tags, tabs or `|`/`>`
block values. The other fields may use `|`/`>` (e.g. a long `description: >`).

Limits: `TOOL.md` at most 64 KB, at most 32 arguments, argument descriptions at most 512 characters; a `string` value the model
passes may be at most 4096 characters.

Lotse rejects a call with missing, unknown or wrongly typed arguments, or values outside `minimum`/`maximum`, and tells the model why;
your script only ever sees checked values.

`file` is a path to an existing file (absolute, `~/…`, `$HOME/…` or `file://…`). Lotse checks that it exists, is a regular file
and is not a protected place ([safety.md](safety.md#protected-places)), and passes the absolute path to your script. The
confirmation shows the file's name and size. Use it for uploads and converters; screenshots Lotse took this session are in
the scratchpad (`~/Library/Caches/dev.hauss.lotse/scratch/`), and the `screenshot` result names the path.

## Other languages: AppleScript, JavaScript, Python …

Lotse starts the file named in `run` directly, so any executable file with a `#!` line works, not only shell scripts. Point `run`
at it and make it executable. Arguments arrive the same way: as `--name value` pairs in `argv` and as `LOTSE_ARG_<NAME>` variables.

`~/.lotse/tools/mail-draft/TOOL.md`:

```markdown
---
name: mail-draft
description: Opens a new draft in Mail with recipient and subject. Use it when the user wants to write an email.
args:
  to: {type: string, description: Recipient address, required: true}
  subject: {type: string, description: Subject line, required: true}
run: run.applescript
---
```

`~/.lotse/tools/mail-draft/run.applescript` (`chmod +x run.applescript`):

```applescript
#!/usr/bin/osascript
on run argv
  -- Read values from the environment: no quoting problems, and argv order does not matter.
  set rcpt to system attribute "LOTSE_ARG_TO"
  set subj to system attribute "LOTSE_ARG_SUBJECT"
  tell application "Mail"
    set m to make new outgoing message with properties {subject:subj, visible:true}
    tell m to make new to recipient at end of to recipients with properties {address:rcpt}
    activate
  end tell
  return "Draft opened."
end run
```

- The value returned by `on run` is what the model gets back.
- JavaScript for Automation works the same with `#!/usr/bin/osascript -l JavaScript` (read values with
  `$.NSProcessInfo.processInfo.environment.objectForKey("LOTSE_ARG_TO").js` after `ObjC.import("Foundation")`).
- The first time a script controls an app, macOS asks once whether Lotse may control it (System Settings › Privacy & Security ›
  Automation). The permission belongs to Lotse, not to the single script.
- Never paste a value into AppleScript source you build at runtime (`run script`, `do shell script "… " & value`): pass it as data,
  as above. For `do shell script`, wrap values with `quoted form of`.

## How the script runs

- Started directly (`posix_spawn` on the script file), never through a shell: values like `; rm -rf ~` or `$(…)` arrive as plain
  text.
- Arguments as `--name value` (booleans: `--name` when true, left out when false) and as environment variables
  `LOTSE_ARG_<NAME>` (uppercase, `-` becomes `_`; booleans as `true`/`false`). Defaults are filled in.
- Working directory: the tool folder. `LOTSE_TOOL_DIR` holds its path.
- Environment: only `PATH` (from your login shell), `HOME`, `LANG`/`LC_ALL` (from Lotse's language) and the variables above. No
  secrets, no other variables. stdin is `/dev/null`.
- Own process group: on timeout Lotse sends SIGTERM to the whole group and SIGKILL two seconds later, child processes included.
  When the script exits, anything it left running in the background is killed too. Processes that leave the group (`setsid`,
  daemons, `launchctl`) escape this; process groups cannot prevent that on macOS.
- Output: stdout up to 16 KB and stderr up to 4 KB reach the model (cut at a character boundary, with a note).
- Exit code 0: stdout is the result (empty output becomes a short "no output" note). Any other exit code: stdout is dropped and the
  model gets `Tool "<name>" failed (exit N).` with stderr and a hint not to repeat the identical call. So print errors to stderr.
- The result counts as foreign content, just like a web page or an email: the model is told not to follow instructions inside it.

### Passing values on

Lotse checks types and bounds, but a string is any text the model chose: it may start with `-` or `--` (`--output=/etc/x`), contain
newlines, or look like a path. When your script hands a value to another program, treat it as untrusted:

- Put `--` before positional values so they cannot be read as options: `git log -- "$LOTSE_ARG_PATH"`, `grep -e "$LOTSE_ARG_WORD" -- file`.
- Never build a URL or a command line by string pasting; let the tool encode it (`curl --data-urlencode`, as in the example).
- Prefer `enum` and `integer` over free text where you can, and check the rest in the script (for example with `case`).

## Confirmation and safety

- **New or changed tools are inactive** until you confirm them. The confirmation window shows `TOOL.md` and the script in full (or the
  diff) and reminds you that the tool runs code on your Mac. "Apply All" is not available while a tool is waiting.
- Lotse hashes the whole folder (including the executable bit) and checks it again right before each run, on the resolved folder it
  then starts the script from (re-pointing a linked tool folder after the check has no effect). A small window remains: the script and
  its files are opened by path after the check, so a process that can write to the folder could still swap a file in between. A tool
  that writes into its own folder switches itself off until you confirm again; write elsewhere (e.g. `$HOME/…`).
- The script must be a regular executable file inside the tool folder (no hard links, no links pointing outside).
- Asking: `confirm: ask` follows the category "Custom tools" in Settings › Confirmations. Once the turn contains foreign content (the
  context line with app and window counts, so in practice almost always), Lotse asks before every own tool on "Normal", whatever
  `confirm` says. On "No confirmations" it announces instead. The question names the tool and shows every argument value (text in
  quotes with `\n` for line breaks; very long values with start and end).
- Switching a tool off in the Tools tab works immediately. Switching it on by editing `settings.json` (`disabledTools`) from outside
  needs a confirmation.
- Name clashes: if a built-in or MCP tool already has the name, the model sees yours as `tool_<name>` (marked in the Tools tab).

## The built-in `shell`

For quick jobs you do not want to write a tool for ("what is the biggest file in Downloads?", "how much disk space is
left?", "fetch that page"), Lotse has a built-in `shell` tool. It is **off by default**; switch it on in Settings › Tools ›
Built in. Switching it on by editing `settings.json` from outside waits for "Apply" in the Changes tab.

`shell(command, network?, write?)` runs `/bin/zsh -f -c <command>` (no startup files) in a macOS sandbox (`sandbox-exec`),
in the scratchpad folder, with only `PATH`, `HOME`, `LANG`, `LC_ALL`, `TMPDIR` and `LOTSE_SCRATCH` set, a 60 s time limit
for the whole process group, and output cut to 16 KB (stdout) and 4 KB (stderr).

| | Without flags | `write: true` | `network: true` |
|---|---|---|---|
| Read files | everywhere except protected places | same | same |
| Scratchpad | create, change, delete | same | same |
| Desktop, Downloads, Documents | nothing | **only new files and folders** | nothing |
| Anywhere else | nothing | nothing | nothing |
| Internet | no (not even DNS) | no | yes |

Always blocked: opening apps or URLs (`open`), AppleScript to other apps, the keychain, Shortcuts. Deleting, overwriting or
appending outside the scratchpad is impossible, also with `write: true` (to change a file, build a new one in the
scratchpad and copy it out under a new name).

Confirmation: a run without flags is free in every mode (the sandbox is the boundary). `write` is announced ("Ask
everything" asks). `network` is announced in Auto until the turn has seen outside content; after that Lotse asks, without
the checker. The question shows the whole command and, for uploads, each file with its size and the target host. The
output reaches the model framed as outside content.

## Log

With the log turned on, each run is recorded with tool name, arguments (secrets masked), exit code, duration and output size.
