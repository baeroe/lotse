# Skills in Lotse

Lotse reads skills in the [Agent Skills](https://agentskills.io) format, from its own folder `~/.lotse/skills/<name>/`
(not `~/.agents/skills` or `~/.claude/skills`; link a skill folder there on purpose if you want to share one).

## Format and limits

```
skills/shop-orders/
  SKILL.md              # front matter: name (= folder name), description; then the guide
  references/format.md  # optional text files the model can read on demand
```

- `name`: equal to the folder name; `a-z`, `0-9`, single `-`, not at start/end, at most 64 chars.
- `description`: required, at most 1024 chars (counted before Lotse removes control characters). Other front-matter keys are allowed and ignored.
- `SKILL.md`: UTF-8, regular file inside the folder, at most 256 KB.
- The front matter accepts `key: value`, quoted values, `|`/`>` block values and indented continuation lines.
- Skill folders may be symbolic links; every file read must resolve to a regular file with a single name inside the
  (resolved) skill folder.

## How the model uses a skill

1. A skill must be approved (Settings › Changes) **and** switched on in Settings › Skills (default: none on).
   Switching one on by editing `settings.json` from outside waits for approval; switching off is immediate.
2. The system prompt gets a "Skills" section with one line per switched-on skill: `name: description`. That line is
   all the model sees until it decides to load the skill, so the description must say **when** to use it, in terms
   the user will say out loud ("whenever the user asks about an order, a delivery or a SHOP order number").
3. The built-in tool `skill(name)` returns SKILL.md without the front matter (at most 64 KB, then cut), followed by
   `Files of this skill, readable with skill(name: "<name>", file: "<path>"); you cannot run scripts:` and a list of
   the files under `references/`, `assets/`, `scripts/` with sizes (up to 3 levels deep, at most 50 lines, then
   `… and N more`).
4. `skill(name, file)` returns one UTF-8 text file from the skill folder (relative path, no `..`, not absolute; at
   most 64 KB, then `[Truncated: …]`). Binary files are refused.
5. Loading a skill needs no confirmation and is not foreign content. **Lotse never executes anything from a skill**:
   `scripts/` can only be read. Put actions into script tools or MCP servers and let the skill say how to use them.

## Writing a good Lotse skill

- Write it in English, like tool descriptions (Lotse's own demo skills are English; the system prompt ends with a
  line naming the answer language). If text the model writes *into* a tool must be in the user's
  language (a ticket title, a mail), say so explicitly: after an English skill the model tends to write English.
- Short. It lands in a small model's context in the middle of a voice turn. Lead with the routine the user will ask
  for most; one bullet per rule.
- Name the tools exactly (`shop-order`, or `<server>_<tool>` for MCP tools with prefix) and which argument comes from
  where ("id comes from shop-orders"; "the project key the user named, e.g. SHOP").
- Say how the spoken answer should sound: one sentence, weekday instead of date string, no ids or paths unless asked.
- Say what to do when something is missing: ask the user, never guess an id or number.
- Every switched-on skill's description costs prompt tokens in every request; keep descriptions to one or two
  sentences and switch off skills that are not needed.

## Shipping skills

- In a pack: `skills/<name>/` listed in `contents` ([packs.md](packs.md)).
- A plain skills repository (no `lotse-pack.json`, `skills/<name>/SKILL.md` or one top-level `SKILL.md`) installs as a
  skills-only pack: `Lotse pack install github:someone/skills-repo`.
- From an agent: `write_skill` in Lotse's MCP server ([mcp.md](mcp.md)); the skill waits for approval and must still
  be switched on by the user.
