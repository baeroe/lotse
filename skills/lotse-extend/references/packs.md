# Packs: lotse-pack.json reference

A pack is a public git repository (or a folder in one) that bundles script tools, skills and MCP server entries.
Installing copies each part into the user's Lotse home; every part then waits for approval in Settings › Changes.

## Layout

Same layout as `~/.lotse`:

```
lotse-pack.json
tools/shop-order/TOOL.md
tools/shop-order/run.sh          # mode 755 in git (git update-index --chmod=+x … if needed)
skills/shop-orders/SKILL.md
mcp/shop.json                    # one MCP server entry
README.md                        # anything not listed in contents is ignored
```

## lotse-pack.json

```json
{
  "name": "shop-demo",
  "description": "Demo pack: look up orders of the SHOP demo store by voice.",
  "version": "1.0.0",
  "minLotse": "0.1.0",
  "contents": ["tools/shop-order", "skills/shop-orders", "mcp/shop.json"]
}
```

| Field | Required | Rule |
|---|---|---|
| `name` | yes | `a-z`, `0-9`, single `-`, not at start/end, at most 64 chars (folder name under `packs/`) |
| `description` | yes | Non-empty, at most 1024 chars |
| `version` | yes | Starts with a letter or digit, then letters, digits, `.`, `+`, `-`; at most 32 chars (`1.0.0`, `2026.12.1`, `1.0.0-beta`) |
| `minLotse` | no | Version like `0.1.0`; an older Lotse refuses the pack ("This pack needs Lotse x or newer") |
| `contents` | yes | 1-64 entries, each exactly `tools/<name>`, `skills/<name>` or `mcp/<server>.json` |

- Unknown fields, `..`, absolute or deeper paths, and duplicates (also differing only in case) make the manifest
  invalid. The file must be a regular file (not a link), at most 64 KB, a JSON object.
- Tool and skill names follow the folder-name rule above; MCP server names: `A-Z a-z 0-9 _ -`, starting with a letter
  or digit, at most 64 chars.

## Validation (all before anything is written)

- Every tool must be valid by [tools.md](tools.md) (executable script included), every skill by [skills.md](skills.md)
  (`name` = folder, `description` present). One invalid part: nothing is installed and the reason is printed.
- `mcp/<server>.json` holds one entry exactly as under `mcpServers` in `mcp.json`: `command`, `args`, `env` or `url`,
  `headers`, plus optional `tools`, `disabledTools`, `disabled`, `prefix`. **`autoApprove` is refused** (a pack cannot
  switch off Lotse's questions). Secrets only as `${NAME}`; see [mcp.md](mcp.md#secrets).
- Files must be in the repository itself: no symbolic link on the way to a part; links inside a part may only point
  inside that part. Each part at most 200 files and 4 MB; the whole pack at most 16 MB; the checkout at most 50 MB.
- Names already used by something that does not come from the same pack are an error (case-insensitive). Lotse never
  overwrites the user's own tools, skills or servers.

## Skills-only repositories

A repository **without** `lotse-pack.json` installs as a skills-only pack when it has `skills/<name>/SKILL.md` folders
(at most 64) or a single `SKILL.md` at its top (or at the given `#path`). The pack is named after the repository or
folder; its version shows as `-`. Tools and MCP entries always need a manifest. `pack link` needs the
`skills/<name>/` layout (a top-level SKILL.md can only be installed).

## Commands

```sh
Lotse pack install github:someone/lotse-shop               # default branch
Lotse pack install github:someone/packs/shop@v1.2.0        # folder in a repo, pinned to a tag/branch/commit
Lotse pack install https://git.example.com/me/pack.git#sub/folder@main
Lotse pack install file:///abs/path/repo  |  ~/code/my-pack  |  ./my-pack   # local git repository
Lotse pack link ~/code/my-pack        # development: tools/skills become links, MCP entries are copied; uninstall an installed copy first
Lotse pack list                       # packs, origin, and each part: active / waiting for confirmation / invalid / missing
Lotse pack update [<name>]            # fetch the same ref again (link mode: re-read the folder)
Lotse pack uninstall <name>           # alias: remove
```

- `Lotse` is `/Applications/Lotse.app/Contents/MacOS/Lotse` (or `build/Lotse.app/…` from source). No window opens.
  `pack` must be the first argument. Exit code 0 on success, 1 on error (`error: …` on stderr), 2 on usage errors.
- Only `https` and `file` transports; no ssh, no credentials, no query in the address: packs are public.
- Git runs without hooks, templates, submodules, LFS filters, credential helpers or the user's git config, with a time
  limit. Nothing from the pack runs while installing.
- Installing reads **committed** content of a git repository. Uncommitted edits are not installed; commit first (or
  use `pack link` while developing).
- A pack is pinned to the commit it was installed from. `update` changes parts only when the ref moved; changed parts
  wait for approval again (a waiting MCP server keeps running the confirmed version).
- `uninstall` takes effect immediately and deletes only parts that are unchanged since installing (switching an MCP
  server off does not count as a change); edited parts stay and the output says so.
- The same operations exist in Settings › Packs and as `list_packs` / `install_pack` / `uninstall_pack` in Lotse's MCP
  server ([mcp.md](mcp.md)).

## Publishing

1. Public GitHub repository with `lotse-pack.json` at the top (or in a folder: users install `github:you/repo/folder`).
2. Commit scripts with mode 755. Keep data the scripts need inside the tool folder; scripts must not write there.
3. Add the GitHub topic **`lotse-pack`**: "Search…" in Lotse's Packs tab lists repositories with that topic (name,
   description, stars), only when the user clicks it.
4. Tag releases (`v1.0.0`) so users can pin `@v1.0.0`.
5. README: what it does, the install line, which permissions macOS will ask for (e.g. Automation for Mail), and any
   secret the user has to add in Settings › MCP Servers › Secrets.
