# Lotse as an MCP server

Other agents (Claude Code, Codex, any MCP client) can maintain Lotse for you: write script tools, skills, MCP server entries
and custom instructions, and install packs ([packs.md](packs.md)). Nothing they write becomes active on its own. Lotse shows every new or changed item in the settings tab
"Changes" with a full diff, and it stays inactive until you click "Apply". Deleting takes effect
immediately, as it does in the app.

## Start

The server is the Lotse binary itself, started with `--mcp`. It speaks MCP over stdio and runs without a window, menu bar
icon, microphone or model. It does not start or talk to a running Lotse app; both can run at the same time. The examples
assume `Lotse.app` in `/Applications`; built from source it is the absolute path of `build/Lotse.app/Contents/MacOS/Lotse`.

```sh
/Applications/Lotse.app/Contents/MacOS/Lotse --mcp
```

It works on the Lotse home folder: `~/.lotse`, or `$LOTSE_HOME` if that is set. Lotse must have started there once before
(and finished moving an old `~/.config/lotse`, if it moves one); until then every write tool answers "Start Lotse once first". The server
never creates the folder. `--mcp` must be the first argument.

### Claude Code

```sh
claude mcp add lotse -- /Applications/Lotse.app/Contents/MacOS/Lotse --mcp
```

### Any stdio client

```json
{
  "mcpServers": {
    "lotse": {
      "command": "/Applications/Lotse.app/Contents/MacOS/Lotse",
      "args": ["--mcp"]
    }
  }
}
```

To work on another home folder (a test profile, for example), add `"env": {"LOTSE_HOME": "/path/to/home"}`.

## Tools

| Tool | Does | Read-only |
|---|---|---|
| `list_tools`, `read_tool` | List script tools / read all files of one, with state | yes |
| `write_tool` | Create or replace `tools/<name>/`: `tool_md`, `script` (made executable), optional `files` | no |
| `delete_tool` | Delete a tool folder (immediately) | no |
| `list_skills`, `read_skill` | List skills / read all files of one, with state | yes |
| `write_skill` | Create or replace `skills/<name>/`: `skill_md`, optional `files` | no |
| `delete_skill` | Delete a skill folder (immediately) | no |
| `list_mcp_servers` | Entries of `mcp.json`, values that look like secrets shown as `<hidden>` | yes |
| `write_mcp_server` | Create or replace one entry in `mcp.json`; all other entries stay as they are | no |
| `delete_mcp_server` | Remove one entry from `mcp.json` (immediately) | no |
| `read_instructions`, `write_instructions` | Custom instructions (`instructions.md`, at most 4000 characters) | read / no |
| `status` | Per kind: what is active, what waits for confirmation, what is invalid and why | yes |
| `list_packs` | Installed packs with source, pinned commit and the state of each part | yes |
| `install_pack` | Install (or update) a pack from `source`: `github:user/repo[/path][@ref]`, an https/file git address or an absolute local path; parts wait for confirmation | no |
| `uninstall_pack` | Remove a pack's unchanged parts and its checkout (immediately); changed parts stay | no |

Every successful write answers `Written. Waiting for confirmation in Lotse.` plus the name. If the content is exactly what you
already confirmed (or a change only switches an MCP server or tool off), it says that it is active instead. Results of
`list_*`, `read_*` and `status` are JSON.

States:

- **active**: confirmed in Lotse and unchanged. Lotse's settings can still switch it off, and skills must be switched on in
  Settings › Skills; the server cannot see those settings.
- **waiting**: new or changed, waits for "Apply" in Settings › Changes. A waiting change to an MCP server or the instructions keeps the
  previously confirmed version in use; a waiting tool or skill is inactive.
- **invalid**: Lotse cannot use it (the reason is included), for example a `TOOL.md` with an unknown field.

## Checks

The server applies the same rules as the app, and rejects a write with the reason before anything is written:

- Names: tools and skills `a-z`, `0-9` and single `-` (the folder name, at most 64 characters); MCP servers `A-Z`, `a-z`,
  `0-9`, `_`, `-`.
- `TOOL.md` and `SKILL.md` must parse (see [tools.md](tools.md) and the Agent Skills format); the script must start with `#!`.
- Extra files: relative paths inside the folder only (no `..`, no absolute paths, no hidden names, no control or text
  direction characters, at most 4 levels), text only, at most 32 files, 256 KB each, 1 MB in total. A write replaces the whole folder: files you do not send are gone.
- Nothing is written through symbolic links: a tool or skill folder that is a link, a linked `tools/` or `skills/` folder, or
  a linked `mcp.json`/`instructions.md` is refused. Deleting a linked tool or skill removes only the link. `read_tool` and
  `read_skill` do not read linked folders either (they could point anywhere, including Lotse's own files).
- Files are written next to the target and then swapped in (`rename`), so Lotse never sees half a folder.
- `write_mcp_server` keeps switches you omit (`tools`, `disabledTools`, `disabled`, `prefix`) and the user's `autoApprove` list.
  A new server name must differ from existing ones in more than upper/lower case. Lotse and the server take the same lock
  (`.mcp.json.lock` in the home folder) while they change `mcp.json`, so neither overwrites the other's change.

### Secrets

`mcp.json` is plain text, and whatever an agent sends is also in its transcript. So the server never accepts secrets as plain
values. The user stores a secret in Lotse (Settings › MCP Servers › Secrets, saved in the macOS keychain) under a name such
as `GITHUB_TOKEN`, and the entry refers to it as `${GITHUB_TOKEN}` (also inside text: `"Bearer ${API_TOKEN}"`). Lotse fills
in the value when it starts the server: from the keychain first, otherwise from an environment variable of that name in your
login shell. A name found in neither leaves the server unstarted with an error. Lotse gives each server 10 seconds to connect
and 60 seconds per request.

Rejected:

- a literal value in an environment variable or header whose name suggests a secret (`…TOKEN`, `…SECRET`, `…_KEY`,
  `PASSWORD`, `AUTH`, `Authorization`, `X-Api-Key`, …; whole words, digits at the end don't matter: `GITHUB_TOKEN2`,
  `PASSWORD1`), after an argument like `--token`, or in a query parameter like `api_key`. Allowed there: references with at
  most a scheme word in front (`Bearer ${X}`, but not `${X}hunter2`), file paths, and `true`/`false`; an address is not
  (`PASSWORD=https://…`). Names that end in a place (`…_URL`, `…_URI`, `…_ENDPOINT`, `…_HOST`, `…_PATH`, `…_FILE`, `…_DIR`,
  such as `OAUTH_TOKEN_URL` or `--auth-url`) don't count as secret names;
- user name and password before the host, or a secret-named query parameter, in any http(s) address (in `url`, `env`,
  `headers` or `args`);
- anything with the prefix of a known token (`ghp_`, `github_pat_`, `sk-`, `xoxb-`, `AKIA`, a JWT, …).

Values that only look random (long, letters and digits mixed) are written with a warning, because that also matches IDs and
checksums; the entry waits for confirmation with its full diff in Lotse anyway.

## What the server does not touch

It writes only `tools/`, `skills/`, `mcp.json`, `instructions.md` and the lock file `.mcp.json.lock` in the Lotse home, and
for packs `packs/`, `packs.lock.json` and `.packs.lock`. It never writes `state/` (Lotse's
record of what you confirmed), and it does not read or write memory, history, logs, the keychain or `settings.json`.
