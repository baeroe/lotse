# Packs

A pack is a git repository that shares script tools, skills and MCP server entries with other Lotse users, much like
herdr plugins. Installing is one command or one click; nothing from a pack runs until you have read and confirmed it in
Lotse's settings tab "Changes" (scripts with their full code, updates as a diff).

## Install, update, remove

From the command line (the same binary as the app, no window opens):

```sh
Lotse=build/Lotse.app/Contents/MacOS/Lotse                # after `make build`; or wherever you put Lotse.app
$Lotse pack install github:someone/lotse-weather          # default branch
$Lotse pack install github:someone/packs/weather@v1.2.0   # a folder in a repository, pinned to a tag
$Lotse pack install https://git.example.com/me/pack.git#sub/folder@main
$Lotse pack install ~/code/my-pack                         # a local git repository
$Lotse pack link ~/code/my-pack                            # development: use the folder in place
$Lotse pack list
$Lotse pack update            # all packs; or: pack update weather
$Lotse pack uninstall weather  # or: pack remove weather
```

Errors exit with code 1, wrong usage with code 2.

The same is available in Lotse's settings (tab "Packs") and, for other agents, in Lotse's MCP server (`list_packs`,
`install_pack`, `uninstall_pack`, see [mcp-server.md](mcp-server.md)).

- **Sources:** `github:user/repo[/path][@ref]`, `https://…[#path][@ref]`, `file://…[#path][@ref]`, or a local path to a git
  repository (`/…`, `~/…`, `./…`). `@ref` is a branch, tag or commit. Only `https` and `file` are used; no ssh, no
  credentials: packs are public.
- **Pinned:** a pack is pinned to the commit it was installed from. Nothing moves until you run `update`, which fetches the
  same ref again (or the default branch). Changed parts then wait for confirmation; until you confirm, a changed tool or
  skill is inactive and a changed MCP server keeps running with the version you confirmed before.
- **Copied, not linked:** Lotse keeps the checkout in `~/.lotse/packs/<name>/` and copies each part to
  `~/.lotse/tools/<name>`, `~/.lotse/skills/<name>` or into `~/.lotse/mcp.json`. `~/.lotse/packs.lock.json` records the
  source, commit, install time and the parts of every pack.
- **Names:** a part whose name is already taken by something that does not come from the same pack is an error; Lotse never
  overwrites your own tools, skills or servers.
- **Removing** takes effect immediately. It deletes only parts that belong to the pack and are unchanged since installing;
  parts you edited stay where they are (the output says so). Switching an MCP server off does not count as a change.
- **Link mode** (`pack link <folder>`) is for writing a pack: tools and skills become symbolic links to the folder, MCP
  entries are copied. Every change in the folder waits for confirmation like any other change; `pack update <name>` reads
  the folder again (new or removed parts, MCP entries). If a pack with that name is already installed, uninstall it first.
- **Safety while installing:** git runs without hooks, templates, submodules, LFS filters, credential helpers or your git
  configuration, with a time limit, and stops when the checkout grows beyond 50 MB. Nothing from the pack is executed while
  installing.
- **Where it shows:** each part shows its origin (`github:user/repo@abc1234`, or `local: <path>`) in the "Changes" tab
  and in the Tools, Skills and MCP Servers tabs, but only while its content is exactly what the pack installed;
  otherwise it says "origin unknown". Lotse refuses to work with a `packs.lock.json` that does not pass its checks (fix or
  remove it by hand).

## Build a pack

A pack is a repository (or a folder in one) with `lotse-pack.json` and the same layout as `~/.lotse`:

```
lotse-pack.json
tools/weather/TOOL.md
tools/weather/run.sh          # executable (chmod +x, committed with mode 755)
skills/forecast/SKILL.md
mcp/weather.json
README.md                     # anything not listed in contents is ignored
```

`lotse-pack.json`:

```json
{
  "name": "weather",
  "description": "Weather and forecasts from open data.",
  "version": "1.0.0",
  "minLotse": "0.1.0",
  "contents": ["tools/weather", "skills/forecast", "mcp/weather.json"]
}
```

- `name`: a-z, 0-9 and single `-`, at most 64 characters (it is the folder name under `packs/`).
- `description`: at most 1024 characters. `version`: like `1.0.0`; letters, digits, `.`, `+` and `-`, starting with a letter
  or digit, at most 32 characters. `minLotse` (optional): the oldest Lotse version the pack works with; older Lotse
  versions refuse to install it.
- `contents`: 1 to 64 parts, each `tools/<name>`, `skills/<name>` or `mcp/<server>.json`. Unknown fields, paths with
  `..`, absolute paths, deeper paths and duplicates make the manifest invalid. The manifest is at most 64 KB.
- Tools follow [tools.md](tools.md), skills the Agent Skills format (`SKILL.md` with `name` = folder name and
  `description`, at most 1024 characters, counted before Lotse removes
  control characters). They must be valid; otherwise nothing is installed and the reason is shown.
- `mcp/<server>.json` holds one entry as it would appear under `mcpServers` in `mcp.json`: `command`, `args`, `env` or
  `url`, `headers`, plus `tools`, `disabledTools`, `disabled`, `prefix`. `autoApprove` is not allowed (a pack cannot skip
  Lotse's confirmations). **Secrets only as references** like `${WEATHER_TOKEN}`: the user stores the value in Lotse
  (Settings › MCP Servers › Secrets). Literal values where a secret belongs, credentials in addresses and known token
  formats make the pack invalid.
- Files must be in the repository itself: a part may not be reached through a symbolic link, and links inside a part may
  only point to files inside that part. Each part holds at most 200 files and 4 MB, the whole pack at most 16 MB.

**Skills repositories work as they are:** a repository without `lotse-pack.json` that contains `skills/<name>/SKILL.md`
folders, or a single `SKILL.md` at its top (or at the given path), installs as a skills-only pack named after the
repository or folder. Tools and MCP servers always need a manifest.

## Make it findable

Add the GitHub topic **`lotse-pack`** to the repository. "Search …" in Lotse's Packs tab lists repositories with that
topic (name, description, stars) via the public GitHub search; Lotse contacts GitHub only when you click it, and installs
only when you click "Install".
