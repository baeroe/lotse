# MCP in Lotse

Two directions: Lotse **uses** MCP servers listed in `~/.lotse/mcp.json`, and Lotse **is** an MCP server
(`Lotse --mcp`) that lets a coding agent write tools, skills, MCP entries and instructions for the user.

## mcp.json

The usual `mcpServers` format. Edit it in Settings › MCP Servers, via `write_mcp_server`, or by hand (every new or
widened entry then waits for approval).

```json
{
  "mcpServers": {
    "shop": {
      "command": "shop-mcp",
      "args": ["--stdio"],
      "env": {"SHOP_TOKEN": "${SHOP_TOKEN}"},
      "tools": ["list_orders", "get_order"],
      "disabledTools": [],
      "disabled": false,
      "prefix": true
    },
    "shop-cloud": {
      "url": "https://shop.example.com/mcp",
      "headers": {"Authorization": "Bearer ${SHOP_TOKEN}"}
    }
  }
}
```

| Key | Type | Meaning |
|---|---|---|
| `command` | string | stdio server: program to start (found via the user's login-shell `PATH`, so `npx`, `uvx`, `pnpm` work like in Terminal) |
| `args` | string list | Arguments for `command` (at most 64) |
| `env` | string map | Extra environment for `command`, merged over the login-shell environment; names `[A-Za-z_][A-Za-z0-9_]*` |
| `url` | string | Streamable HTTP server, `http(s)://` with host. Redirects to another origin are refused |
| `headers` | string map | HTTP headers for `url` only |
| `tools` | string list | Allow list of original tool names; only these reach the model. Absent = all |
| `disabledTools` | string list | Original tool names switched off |
| `disabled` | bool | `true` switches the whole server off |
| `prefix` | bool | Default `true`: the model sees `<server>_<tool>`. `false` for gateways whose names already carry prefixes (on a clash the later tool still gets the prefix) |
| `autoApprove` | string list | Tools the user allowed with "Yes, always". Written by Lotse; never from a pack or an agent |

- Exactly one of `command` or `url`. `headers` only with `url`; `args`/`env` only with `command`. Values at most 4096
  chars, no NUL.
- Server names: `A-Z a-z 0-9 _ -`, starting with a letter or digit, at most 64 chars; they prefix tool names. Names
  that differ only in case are refused by `write_mcp_server`.
- Timeouts: 10 s to connect, 60 s per request.
- Approval: a new or changed entry waits in Settings › Changes and the previously confirmed version keeps running.
  Removing an entry, `disabled: true`, adding to `disabledTools` or narrowing `tools` take effect at once;
  switching on or widening from outside waits. Changing `prefix` waits like any change.
- Every MCP tool call asks first on the level "Normal" unless the user answered "Yes, always" for that tool
  (`autoApprove`). The category "MCP tools without approval" in Settings › Confirmations can set this to announce.
- A tool's `readOnlyHint` annotation marks it read-only for Lotse (watches, invented-action guard), never for
  confirmations. MCP arguments are not pre-checked by Lotse; the server's error text goes to the model.
- Many tools hurt a small model: the MCP tab warns from 30 active tools on. Use `tools` to offer only what voice
  requests need.

### Secrets

`mcp.json` is plain text and whatever an agent writes is in its transcript, so secrets are never values:

1. The user stores the secret in Lotse: Settings › MCP Servers › Secrets (macOS keychain), under a name like
   `SHOP_TOKEN` (`[A-Za-z_][A-Za-z0-9_]*`).
2. The entry refers to it as `${SHOP_TOKEN}`, also inside text (`"Bearer ${SHOP_TOKEN}"`). It is substituted in
   `args`, `env` values, `url` and `headers` values (not in `command` or keys) when the server starts. Lotse looks the
   name up in the keychain first, then in its login-shell environment; an unknown name stops that server with an error.

Rejected (by `write_mcp_server`, by pack installs, before anything is written):

- a literal value in an `env` variable or header whose name suggests a secret (`…TOKEN`, `…SECRET`, `…_KEY`,
  `PASSWORD`, `AUTH`, `Authorization`, `X-Api-Key`, …; whole words, trailing digits ignored), after an argument like
  `--token`, or in `--token=…`. Allowed there: references with at most a scheme word in front (`Bearer ${X}`), file
  paths, `true`/`false`. Names ending in a place (`…_URL`, `…_URI`, `…_ENDPOINT`, `…_HOST`, `…_PATH`, `…_FILE`,
  `…_DIR`) are not secret names;
- user name/password or a secret-named query parameter (`api_key=…`) in any http(s) address;
- known token prefixes anywhere (`ghp_`, `github_pat_`, `sk-`, `xoxb-`, `AKIA`, JWTs, …).

Random-looking values (long, mixed letters and digits) are written with a warning only.

## `Lotse --mcp`: Lotse as an MCP server

The Lotse binary started with `--mcp` as its **first** argument speaks MCP over stdio, without window, microphone or
model, and works on `~/.lotse` (or `$LOTSE_HOME`). Lotse must have started there once; until then every write answers
"Start Lotse once first". It never creates the home folder.

```sh
claude mcp add lotse -- /Applications/Lotse.app/Contents/MacOS/Lotse --mcp
```

Any stdio client: `{"command": "/Applications/Lotse.app/Contents/MacOS/Lotse", "args": ["--mcp"]}`, optionally
`"env": {"LOTSE_HOME": "/path/to/test-home"}`. Built from source: the absolute path of
`build/Lotse.app/Contents/MacOS/Lotse`.

### The 17 tools

| Tool | Arguments | Does |
|---|---|---|
| `list_tools` | - | Script tools with description and state |
| `read_tool` | `name` | All files of one tool and its state |
| `write_tool` | `name`, `tool_md`, `script`, `files?` | Create/replace `tools/<name>/`; script must start with `#!`, made executable |
| `delete_tool` | `name` | Delete the folder (immediately) |
| `list_skills` | - | Skills with description and state |
| `read_skill` | `name` | All files of one skill and its state |
| `write_skill` | `name`, `skill_md`, `files?` | Create/replace `skills/<name>/` |
| `delete_skill` | `name` | Delete the folder (immediately) |
| `list_mcp_servers` | - | Entries of mcp.json, secret-looking values as `<hidden>` |
| `write_mcp_server` | `name`, `command?`, `args?`, `env?`, `url?`, `headers?`, `tools?`, `disabledTools?`, `disabled?`, `prefix?` | Create/replace one entry; omitted switches and `autoApprove` are kept |
| `delete_mcp_server` | `name` | Remove one entry (immediately) |
| `read_instructions` | - | `instructions.md` and its state |
| `write_instructions` | `text` | Replace `instructions.md` (at most 4000 chars) |
| `status` | - | Per kind: active, waiting, invalid (with reason) |
| `list_packs` | - | Installed packs: source, pinned commit, state per part |
| `install_pack` | `source` | Install or update a pack (`github:user/repo[/path][@ref]`, https/file git address, absolute local path) |
| `uninstall_pack` | `name` | Remove unchanged parts and the checkout (immediately) |

- Arguments are checked strictly (unknown keys, wrong types, missing required). `files` is a map
  `relative path → text content`: at most 32 files, 256 KB each, 1 MB total, at most 4 levels, no `..`, no absolute
  or hidden names, text only. **A write replaces the whole folder**: files you do not send are gone, so `read_tool`
  first when changing one file.
- `tool_md` / `skill_md` are validated with the same rules as the app; an invalid one is rejected with the reason and
  nothing is written.
- Success answers `Written. Waiting for confirmation in Lotse.` plus the name; if the content is exactly what the
  user already approved (or a change only switches something off) it says it is active. `list_*`, `read_*` and
  `status` answer JSON with states `active`, `waiting`, `invalid`.
- "active" means approved and unchanged. The server cannot see Lotse's settings: a skill may still be switched off in
  Settings › Skills, a tool in the Tools tab.
- It writes only `tools/`, `skills/`, `mcp.json`, `instructions.md` (plus `.mcp.json.lock`), and for packs `packs/`,
  `packs.lock.json`, `.packs.lock`. It never touches `state/`, `settings.json`, memory, history, logs or the keychain,
  never writes through symbolic links and does not read linked tool/skill folders.

### Agent workflow

1. `status` (and `read_tool`/`read_skill` before changing something).
2. `write_tool` / `write_skill` / `write_mcp_server`. On a rejection, fix what the message names and write again.
3. Tell the user exactly: "It waits for your confirmation in Lotse › Settings › Changes" (and "switch the skill on in
   Settings › Skills" for skills, "add the secret SHOP_TOKEN in Settings › MCP Servers › Secrets" for secrets).
4. After the user approved, `status` shows `active`. Never claim that earlier.
