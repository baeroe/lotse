---
name: lotse-extend
description: Use when building, debugging or publishing something that extends Lotse, the local macOS voice assistant - a script tool (TOOL.md + script in ~/.lotse/tools), an Agent Skill for Lotse (~/.lotse/skills), an MCP server entry (~/.lotse/mcp.json), a pack (lotse-pack.json, `Lotse pack install/link/update`), or when driving Lotse's own MCP server (`Lotse --mcp`, write_tool, write_skill, install_pack). Also when a Lotse tool is "invalid", stays inactive, or a pack refuses to install. Not for installing or configuring Lotse itself (see lotse-setup).
---

# Extending Lotse

Lotse is a push-to-talk voice assistant for macOS. A local model (Ollama, by default `qwen4-128k`) hears a short
request, picks tools, and answers in one or two spoken sentences. Everything a user adds lives in `~/.lotse`
(or `$LOTSE_HOME`). For installing and configuring Lotse itself, use the `lotse-setup` skill.

## Pick the extension type

| You want | Build | Reference |
|---|---|---|
| One action or lookup the model can call (a CLI, an API, AppleScript, a local file) | **Script tool**: `tools/<name>/TOOL.md` + executable script | [references/tools.md](references/tools.md) |
| Guidance: how to use several tools together, fixed formats, house rules ("tickets always have Problem/Acceptance") | **Skill**: `skills/<name>/SKILL.md` (Agent Skills format; Lotse never runs its files) | [references/skills.md](references/skills.md) |
| A service that already has an MCP server, or many related tools with shared state/auth | **MCP server entry** in `mcp.json` (stdio or Streamable HTTP) | [references/mcp.md](references/mcp.md) |
| Share any mix of the above with other people | **Pack**: git repo with `lotse-pack.json` | [references/packs.md](references/packs.md) |
| Write all of this from a coding agent without touching files by hand | **Lotse's MCP server**: `Lotse --mcp` (17 tools) | [references/mcp.md](references/mcp.md#lotse---mcp-lotse-as-an-mcp-server) |

Rules of thumb: prefer a script tool for 1-5 small actions (no daemon, easy to read for the user who must approve the
code). Prefer MCP when a server exists or the tools need a session. Add a skill when the model needs to know *how* to
combine tools, not to do anything new. A working example pack (one tool with two arguments plus one skill) is in
[assets/example-pack/](assets/example-pack/): `lotse-pack.json`, `tools/shop-order/TOOL.md`, `tools/shop-order/run.sh`,
`tools/shop-order/orders.csv`, `skills/shop-orders/SKILL.md`.

## The confirmation model (never work around it)

- **Nothing new runs on its own.** A new or changed tool, skill, MCP entry or instruction waits in Lotse's settings tab
  "Changes" ("Änderungen" in German) with a full diff (scripts with their complete code) until the user clicks "Apply".
  A waiting tool or skill is inactive; a waiting MCP entry keeps the previously confirmed version running.
- Lotse hashes every tool folder (including the executable bit) and re-checks it right before each run. Editing a tool
  after approval switches it off until the user approves again; a tool that writes into its own folder disables itself.
- Skills must additionally be switched on in Settings › Skills.
- `~/.lotse/state/` is Lotse's record of what was approved. **Never write, copy, restore or delete anything in
  `state/`**, never edit `settings.json` to re-enable things, and never tell the user a change is "active" before
  they approved it. Deleting takes effect at once; adding and relaxing always wait. Say so: "It waits for your
  confirmation in Lotse › Settings › Changes."

## Safety rules

- **No secrets in files.** MCP entries refer to secrets as `${NAME}` (e.g. `"Authorization": "Bearer ${SHOP_TOKEN}"`);
  the user stores the value in Settings › MCP Servers › Secrets (macOS keychain). Literal tokens, credentials in URLs
  and known token prefixes are rejected. Script tools get **no** secrets and no environment beyond `PATH`, `HOME`,
  `LANG`, `LC_ALL`, `LOTSE_TOOL_DIR`, `LOTSE_ARG_*`. Lotse fills in `${NAME}` secrets only for MCP entries, so a
  service that needs a token belongs in an MCP server, not in a script tool.
- **`confirm`**: `ask` (default) for anything that changes or sends something; `announce` for harmless changes;
  `never` only for pure reads. After any foreign content in a turn (in practice always: the context line counts) Lotse
  asks before every script tool on the level "Normal", whatever `confirm` says.
- **`readonly: true`** only if the tool changes nothing. Only read-only tools may run in background watches, and the
  guard against invented actions treats non-read-only calls as writes.
- **`timeout`**: set it (1-300 s, default 30) to what the slowest real call needs.
- **Tool output is foreign content.** The model is told not to follow instructions in it. Do not print text meant as
  instructions; print data.
- Treat every argument as untrusted: `--` before positional values, `curl --data-urlencode`, `quoted form of` in
  AppleScript, never build shell or AppleScript source from a value.

## Designing for voice and small local models

The user speaks and listens; the model is small and sees every tool schema in every request.

- **Descriptions in English**, model-facing, saying *what* and *when*: "Weather forecast for a city. Use it for
  questions about the weather outside." Name the output format and where ids come from ("id comes from shop-orders").
- **Few, clear arguments.** Prefer `enum` and bounded `integer` over free text; give `default`s; mark `required` only
  what the model must always pass; put an example in the description (`"Order number, e.g. SHOP-1001"`).
- **Short output, already spoken-friendly**: one line per item, no tables, no ANSI, no raw JSON dumps unless the
  model needs fields. Cut long lists and say so ("first 10 of 42").
- **Errors that say what to do**, on stderr with exit code 1: "No order SHOP-9999. Ask the user to repeat the order
  number." Never fail silently; never print a success line on failure.
- **Mark read-only tools** (`readonly: true`, `confirm: never`) so they are fast and usable in watches.
- Few tools: Lotse's MCP tab warns from 30 active tools on that many tools make the model slower and less accurate.
  Merge near-duplicates; an `enum` action argument fits only when the actions share all other arguments.

Run through [references/checklist.md](references/checklist.md) before calling a tool done.

## Test locally (never in the user's real `~/.lotse` while developing)

```sh
Lotse=/Applications/Lotse.app/Contents/MacOS/Lotse          # or build/Lotse.app/Contents/MacOS/Lotse from source
export LOTSE_HOME=$(mktemp -d)/home                           # throwaway home
mkdir -p "$LOTSE_HOME/state" && printf '{"version":1,"entries":[]}' > "$LOTSE_HOME/state/approved.json"
cd my-pack && git init -q && git add -A && git commit -qm wip  # install reads a git repository (committed state)
$Lotse pack install "$PWD"     # validates every part; any invalid TOOL.md/SKILL.md/MCP entry -> nothing installed
$Lotse pack list               # parts and their state: waiting / active / invalid
# Run the script exactly as Lotse does: from its own folder, with argv AND environment, nothing else inherited.
(cd tools/<name> && env -i PATH="$PATH" HOME="$HOME" LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 LOTSE_TOOL_DIR="$PWD" \
  LOTSE_ARG_CITY=Berlin ./run.sh --city Berlin; echo "exit $?")
```

A script that reads data files by relative path only works with the tool folder as working directory (Lotse sets it;
a call from elsewhere fails), and a script that reads `LOTSE_ARG_*` sees nothing if you pass only `--name value`.
Test with both, as above. Also test the failure path: unknown value, empty value, a value like `; rm -rf ~`.

- The `state/approved.json` line stands in for "Lotse has started here once"; without it every write answers "Start
  Lotse once first". Never create it in a real home.
- During development against the real app use `Lotse pack link <folder>` (tools and skills become links to your
  folder; every edit waits for approval) and `Lotse pack update <name>` after adding or removing parts. A pack that is
  already installed must be uninstalled first (`Lotse pack uninstall <name>`), otherwise `link` refuses.
- The Tools/Skills tabs and `pack list` show *why* something is invalid (e.g. `tools/x: Unknown field “confrm” in the header`).
- With the trace on, `~/Library/Logs/Lotse/trace-<date>.jsonl` has a `script` line per run (exit code, ms, bytes).

## Common mistakes

| Symptom | Cause |
|---|---|
| `Unknown field “…” in the header` | Typo or unsupported key in TOOL.md; only `name description args confirm timeout run readonly` |
| `Script “run.sh” isn’t executable` | `chmod +x run.sh` and commit mode 755 (`git update-index --chmod=+x`) |
| `name “x” doesn’t match the folder name` | `name` must equal the folder name (a-z, 0-9, single `-`) |
| `“:” missing after “e.g. Berlin” (put commas in values in quotes)` | Unquoted `,` inside `{…}` in `args`: quote the description |
| `default “3” doesn’t fit type integer` | Quoted defaults are strings; write `default: 3` |
| `block values (\| and >) aren’t supported here` | `\|` or `>` inside `args`; one line, quoted (top-level `description: >` is fine) |
| Model passes free text where you expected a value | Use `enum`/`integer` with bounds instead of `string` |
| "Tool is no longer active" | Folder changed after approval (or the tool wrote into it); approve again |
| Pack refused: name taken | A tool/skill/server with that name exists and is not from this pack; Lotse never overwrites |
| MCP entry rejected | Literal secret, `autoApprove` in a pack, both `command` and `url`, or `headers` on a stdio server |
