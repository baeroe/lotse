---
name: lotse-setup
description: Use when installing, building, setting up, configuring or troubleshooting Lotse, the local macOS push-to-talk voice assistant - macOS permissions, first start, ~/.lotse and settings.json, the talk key, language, confirmation levels, the model (Ollama, num_ctx variant, thinking level, cloud opt-in for Anthropic/OpenAI/Google), speech recognition and read-aloud (Apple or an OpenAI-compatible endpoint such as a local whisper or mlx-audio server), words.md, instructions.md, memory.md, watches, the island, the trace log, or the `Lotse` command line. Not for writing tools, skills, MCP entries or packs for Lotse (see lotse-extend).
---

# Setting up and configuring Lotse

Lotse is a menu-bar app for macOS 27 on Apple Silicon: hold the talk key, speak, release; a model picks tools and a
short answer appears (and is optionally read aloud) in an island below the notch. It never moves the mouse or types.
To build tools, skills, MCP entries or packs for it, use the `lotse-extend` skill.

## How to change settings (rule for agents)

1. **Prefer the app.** Every setting has a tab in Lotse › Settings (General, Voice, Confirmations, Memory, Protocol,
   MCP Servers, Skills, Tools, Packs, Permissions, Changes). What the user sets there applies at once.
2. Editing `~/.lotse/settings.json` (or other files in `~/.lotse`) by hand or from an agent works, but anything that
   **relaxes** a rule waits: a lower confirmation level, a category from "ask" to "announce", a skill switched on, a
   tool switched back on, a new speech endpoint, a cloud model. Until the user clicks "Apply" in Settings › Changes
   ("Änderungen" in German) the previous, stricter value stays in effect, even across restarts. Tell the user so.
3. Tightening (switching off, asking more, back to Apple/Ollama) applies at once.
4. **Never** write to `~/.lotse/state/`, delete or copy `approved.json`, or try any other way around the approved
   state; never claim a relaxation is active before the user approved it. Deleting `state/` unlocks nothing.
5. API keys and secrets go into the keychain through the app (General › Model for provider keys, MCP Servers › Secrets
   for everything else), never into files, never echoed in chat.

Field-by-field reference: [references/settings.md](references/settings.md). Models: [references/models.md](references/models.md).
Voice: [references/voice.md](references/voice.md).

## Install

Requirements: macOS 27, Apple Silicon, Xcode 27 (Swift 6.4) to build, and [Ollama](https://ollama.com) on this Mac
(`http://127.0.0.1:11434`) unless a cloud model is used.

```sh
git clone <the Lotse repository> lotse && cd lotse
make cert     # once: self-signed code signing certificate "Lotse Dev" in the login keychain
make build    # builds and signs build/Lotse.app
open build/Lotse.app
```

The stable signature keeps macOS permissions across rebuilds; do not re-sign ad hoc or move the app if permissions
should survive. Model setup (needed before the first useful answer):

```sh
ollama pull qwen4
printf 'FROM qwen4\nPARAMETER num_ctx 131072\n' > Modelfile
ollama create qwen4-128k -f Modelfile      # qwen4-128k is Lotse's default model
```

Ollama's default context (4096 tokens) is far too small: the first request alone is about 16 500 tokens.

## Permissions (Settings › Permissions shows each with a button)

| Permission | Needed for |
|---|---|
| Microphone | Hearing the user while the talk key is held |
| Speech Recognition | Apple's on-device recognition (the default) |
| Accessibility | The global talk key, and reading the front app, window and selection for the context line |
| Screen Recording | The `screenshot` tool |
| Automation (asked per app on first use) | Script tools that control apps via AppleScript/JXA |

If Screen Recording is reported missing although it was granted, macOS revoked it: switch Lotse off and on again in
System Settings › Privacy & Security › Screen Recording.

## First start and files

The first start creates `~/.lotse` (override with the `LOTSE_HOME` environment variable) and treats what is already
there as approved, except script tools, which always wait. Settings from an older `~/.config/lotse` are moved into
the default home once.

```
~/.lotse/
  settings.json        all settings (the app writes it too)            -> references/settings.md
  mcp.json             MCP servers (mcpServers format)
  instructions.md      the user's own instructions for the model, at most 4000 characters
  memory.md            what Lotse remembered: one "- entry" per line (at most 300 chars each, file at most 64 KB)
  words.md             custom words and replacements for speech recognition -> references/voice.md
  skills/<name>/       Agent Skills       tools/<name>/   script tools
  packs/<name>/        installed packs, with packs.lock.json next to it
  state/               written by Lotse only: what the user approved. Never touch.
```

- `instructions.md` and `words.md`: what the user saves in the app applies at once; an outside edit waits in Changes.
- `memory.md`: the model adds entries with `remember` (asks first on "Normal"). Entries added from outside wait in
  Changes; deleting lines applies at once. Lotse never rewrites an unreadable memory.md.
- Conversation history: `~/Library/Application Support/Lotse/history.jsonl`. Trace log:
  `~/Library/Logs/Lotse/trace-<YYYY-MM-DD>.jsonl` (kept 7 days, switch in Settings › Protocol; secrets masked, no audio).

## Using it

- Hold the talk key (default: right Option), speak, release. Esc cancels. The island shows what Lotse hears and does.
- Confirmations are answered by voice ("yes"/"no", in five languages) or with a key; no answer within 60 s means
  nothing is done.
- Watches: "remind me every 20 minutes to drink water", "tell me when the mail from Ada arrives, check every 5
  minutes". Up to 10 at once, each at most 24 h; without a named end a check "until" stops after 2 h, reminders and
  "every" checks at 23:00; not kept across restarts. Checks only use read-only tools that would not need a
  confirmation (on "Normal": no MCP tool without "Yes, always", no script tool after foreign content). Stop by voice, with the island's "Stop" button or in
  the menu bar › Watches.
- Packs: Settings › Packs (search by GitHub topic `lotse-pack`) or `Lotse pack install github:user/repo`.

## The `Lotse` command line

`Lotse` is the app binary: `/Applications/Lotse.app/Contents/MacOS/Lotse` or `build/Lotse.app/Contents/MacOS/Lotse`.

| Command | Does |
|---|---|
| `Lotse --mcp` | MCP server over stdio for coding agents (`claude mcp add lotse -- <path to Lotse> --mcp`); writes only wait for approval |
| `Lotse pack install\|link\|update\|uninstall\|list …` | Manage packs without opening a window |
| `Lotse skills list` / `Lotse skills get <setup\|extend> [--file <path>]` | Print the agent skills that ship with this build |

Both `--mcp` and `pack` must be the first argument; both honour `LOTSE_HOME`. From the source tree: `make run`,
`make test`, `make trace` (today's trace as a readable conversation), `make eval` / `make bench` (model benchmark).

## Troubleshooting

| Symptom | Check |
|---|---|
| Talk key does nothing | Accessibility permission; key in General (some keys are refused: Esc, Caps Lock, Return, plain letters) |
| No answer, model error | `ollama list` shows the model from General › Model; Ollama runs on 127.0.0.1:11434 |
| Slow first answer, then fast | Normal: Lotse preloads and warms the model; `keepAlive` keeps it loaded |
| Answers ignore tools / context errors | Model without the `num_ctx 131072` variant |
| A change "does nothing" | It waits in Settings › Changes (badge on the tab, menu bar "Approve Changes (N)…") |
| Skill never used | Approved **and** switched on in Settings › Skills |
| Endpoint key not sent | Over plain http keys go only to hosts in the local network; use https otherwise |
