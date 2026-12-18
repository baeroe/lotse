# Script tools: TOOL.md reference

A script tool is a folder `~/.lotse/tools/<name>/` (or `tools/<name>/` in a pack) with `TOOL.md` and an executable
script. Lotse shows the tool to the model with the declared arguments, checks every call against them, and runs the
script directly, without a shell. stdout is what the model gets back.

## Layout

```
tools/shop-order/
  TOOL.md        # header (YAML front matter) + notes for humans
  run.sh         # executable (chmod +x; committed as 755 in a pack), first line #!
  orders.csv     # any further files the script reads (never written by the script)
```

## Header fields

The header is the block between the first two `---` lines. Everything after it is notes for humans; the model never
sees it. **Unknown or duplicate fields make the tool invalid** (a typo like `confrm` must not silently mean `ask`).

| Field | Required | Value | Default |
|---|---|---|---|
| `name` | yes | Equal to the folder name: `a-z`, `0-9`, single `-`, not at start or end, 1-64 chars | - |
| `description` | yes | What it does and when to use it, for the model; 1-1024 chars after trimming | - |
| `args` | no | Map of arguments (below); without it the tool takes none | none |
| `confirm` | no | `ask`, `announce` or `never` | `ask` |
| `timeout` | no | Whole seconds, 1-300 | `30` |
| `run` | no | Script path inside the folder (no `..`, not absolute, no `~`, no `.`/empty parts) | `run.sh` |
| `readonly` | no | `true` or `false` | `false` |

- `confirm` on the level "Normal": `ask` asks first (category "Custom tools" in Settings › Confirmations can turn
  that into announce), `announce` says what it does, `never` runs silently. **Once a turn contains foreign content
  (the context line with app and window, a tool result, a web page) Lotse asks before every script tool regardless of
  `confirm`**; on the level "No confirmations" it only announces. The question shows every argument value.
- `readonly: true` does not change confirmations. It decides two things: only read-only tools are offered to
  background checks of watches (and only if they would not need a confirmation, so in practice `confirm: never` plus
  `readonly: true`), and Lotse's guard against invented actions counts a call to a non-read-only tool as a write.
- Top-level values may be quoted (`"…"` with `\"`, `\\`, `\n`, `\t`; `'…'` with `''`), plain, or block scalars
  (`description: >` followed by indented lines). Indented continuation lines are folded into one line. `#` after a
  space starts a comment in plain values.
- TOOL.md must be UTF-8, a regular file inside the folder (no hard link), at most 64 KB.

## Arguments (`args`)

Each argument is a small map, inline or as an indented block. At most 32 arguments.

```yaml
args:
  order: {type: string, description: "Order number, e.g. SHOP-1001", required: true}
  detail: {type: enum, values: [short, items], default: short, description: "short = status only, items = with the items"}
  days:
    type: integer
    description: "How many days back"
    default: 7
    minimum: 1
    maximum: 30
```

| Key | Meaning |
|---|---|
| `type` | `string`, `integer`, `number`, `boolean` or `enum` (required) |
| `description` | Shown to the model, at most 512 chars |
| `required` | `true`/`false`; not together with `default` |
| `default` | Used when the model omits the argument (or passes `null`); must match the type and bounds |
| `minimum`, `maximum` | Only for `integer`/`number`; whole numbers for `integer`; `minimum` <= `maximum` |
| `values` | Only for `enum`: non-empty list of distinct plain values, inline `[a, b]` or as `- a` lines |

- Argument names: lowercase letter first, then `a-z`, `0-9`, `_`, `-`, at most 64 chars. Two names that map to the
  same variable (`a-b` and `a_b`) are rejected.
- Unknown keys inside an argument make the tool invalid.

### The MiniYAML subset (inside `args`)

`args` is parsed by a deliberately small, strict parser:

- Inline maps `{a: 1, b: [x, y]}`, inline lists, quoted strings, indented `key: value` blocks and `- item` lists.
- **Inside `{…}` a plain value ends at `,`, `}` or `]`**: put descriptions with commas, colons or brackets in quotes:
  `description: "City, e.g. Berlin"`.
- No anchors (`&`, `*`), tags (`!`), block scalars (`|`, `>`), multi-line plain values, nested lists or maps inside
  lists. Tabs for indentation are an error. A key needs a space after its colon.
- Quoted values are never numbers or booleans: `default: "3"` on an `integer` argument is invalid.

## How Lotse runs the script

- Checks first: missing required, unknown, wrongly typed or out-of-range arguments are rejected with a message to the
  model ("what was wrong, what to do"); strings longer than 4096 chars or containing NUL are rejected. The script only
  ever sees checked values, defaults filled in.
- Started with `posix_spawn` on the file (never `sh -c`): the first line must be `#!…`; the file must be a regular,
  executable file with a single name, inside the tool folder after resolving links.
- **argv**: `--name value` per argument in TOOL.md order; booleans as `--name` when true and left out when false.
- **Environment, and nothing else**: `PATH` (from the user's login shell), `HOME`, `LANG` and `LC_ALL` (from Lotse's
  language, e.g. `de_DE.UTF-8`), `LOTSE_TOOL_DIR` (the resolved tool folder) and `LOTSE_ARG_<NAME>` per argument
  (uppercase, `-` becomes `_`; booleans `true`/`false`; numbers without locale, integers without decimals). No secrets.
- Working directory: the tool folder. stdin: `/dev/null`.
- Own process group: on timeout SIGTERM to the group, SIGKILL 2 s later; when the script exits, anything it left in
  the group is killed. Processes that leave the group (`setsid`, daemons, `launchctl`) escape.
- Output limits: stdout 16 KB, stderr 4 KB reach the model, cut at a character boundary with
  `[Truncated: the first … of ….]`.

### What the model receives

| Outcome | Model sees |
|---|---|
| exit 0, output | trimmed stdout |
| exit 0, no output | `(No output.)` |
| exit != 0 | `Tool "<name>" failed (exit N).` + `Error output:` + stderr (or `No error message.`) + a hint not to repeat the identical call. **stdout is dropped.** |
| killed by signal | `Tool "<name>" was ended by signal N.` + stderr |
| timeout | `Tool "<name>" exceeded its time limit of N s and was stopped.` + stderr |

So: print the result on stdout and exit 0; print the problem and what to do on stderr and exit 1.

Every result, including errors, is foreign content: the model is told not to follow instructions in it.

### Names visible to the model

The tool name is the folder name. If a built-in or MCP tool already uses that name, the model sees it as
`tool_<name>` (the Tools tab marks it).

## Approval

- A new or changed tool (any file in the folder, including the executable bit) is inactive until the user clicks
  "Apply" in Settings › Changes, which shows TOOL.md and the full script.
- Lotse re-hashes the folder right before every run. A tool that writes into its own folder switches itself off;
  write to `$HOME/…` or a temp dir instead.
- Switching a tool off (Tools tab, or `disabledTools` in settings.json) is immediate; switching it on from outside
  waits for approval.

## Example

`tools/shop-order/TOOL.md` from [../assets/example-pack](../assets/example-pack/):

```markdown
---
name: shop-order
description: "Looks up an order in the SHOP demo store: status, delivery date and, if asked, the items. Use it when the user asks where an order is or what is in it."
args:
  order: {type: string, description: "Order number, e.g. SHOP-1001", required: true}
  detail: {type: enum, values: [short, items], default: short, description: "short = status only, items = also list the items"}
confirm: never
timeout: 10
readonly: true
---
Reads orders.csv next to the script; no network.
```

AppleScript or JavaScript for Automation work the same: `run: run.applescript` with `#!/usr/bin/osascript` (or
`#!/usr/bin/osascript -l JavaScript`), values read with `system attribute "LOTSE_ARG_TO"`; the value returned by
`on run` is the result. The first time a script controls an app, macOS asks once whether Lotse may control it.

## Passing values on safely

- `--` before positional values: `git log -- "$LOTSE_ARG_PATH"`, `grep -e "$LOTSE_ARG_WORD" -- file`.
- Never paste values into URLs or command lines: `curl --get --data-urlencode "q=$LOTSE_ARG_QUERY" https://…`.
- AppleScript: read values with `system attribute`, never build source with them; in `do shell script` use
  `quoted form of`.
- Prefer `enum`/`integer`, and validate the rest in the script (`case "$LOTSE_ARG_ORDER" in SHOP-[0-9]*) ;; *) … esac`).
