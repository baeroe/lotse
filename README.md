# Lotse

A local voice assistant for macOS, and a small toolkit to build your own. Hold a key, say what you want, let go: Lotse turns
your words into text, a local model picks the tools that get it done, and a short answer comes back in a little island
below the notch. It runs local models through [Ollama](https://ollama.com) by default; a cloud model from Anthropic,
OpenAI or Google is an opt-in with your own API key ([docs/models.md](docs/models.md)).

Lotse comes with a few built-in tools (look at the screen, save a screenshot, open apps and links, open its own settings, remember
things, read the conversation history, reminders and background checks called watches, what your coding agents are doing) and grows with what you give it: your own script tools, Agent Skills, MCP servers
and packs that bundle all three. It never moves the mouse or types for you.

![The island asks before an MCP tool runs](docs/screenshots/island-confirm.png)

| | |
|---|---|
| ![Settings › Tools](docs/screenshots/settings-tools.png) | ![Settings › Changes: a new tool with its full code](docs/screenshots/settings-changes-tool.png) |

## Requirements

- macOS 27 on Apple Silicon.
- [Ollama](https://ollama.com) running on this Mac (`http://127.0.0.1:11434`).
- A model with tool calling and a large context. Recommended: `qwen4` with a 128k context. Ollama's default context is
  4096 tokens, far too small (the first request alone is around 16 500 tokens), so create a variant with `num_ctx`:

  ```sh
  ollama pull qwen4
  printf 'FROM qwen4\nPARAMETER num_ctx 131072\n' > Modelfile
  ollama create qwen4-128k -f Modelfile
  ```

  `qwen4-128k` is the default model; pick another one in Settings › General.
- Optional instead of Ollama: an API key for Anthropic, OpenAI or Google (Settings › General › Provider, see
  [docs/models.md](docs/models.md)).
- Xcode 27 (Swift 6.4) to build.

## Install

Lotse is built from source and signed with a local, self-signed certificate, so macOS keeps its permissions across rebuilds.

```sh
git clone <this repository> lotse && cd lotse
make cert     # once: creates the code signing certificate "Lotse Dev" in your login keychain
make build    # builds and signs build/Lotse.app
open build/Lotse.app
```

With a self-signed certificate macOS asks for your login password once per secret after every rebuild: keychain
items of apps without a team ID are bound to the exact binary. A free "Apple Development" certificate (Xcode › Settings ›
Accounts › Manage Certificates) has a team ID and avoids that. Put it in a file `local.mk`, which git ignores:

```make
export LOTSE_SIGN_IDENTITY := Apple Development: Your Name (TEAMID)
```

After switching the certificate, grant the permissions once more.

On first start Lotse asks for Microphone and Speech Recognition (to hear you), Accessibility (for the talk key and to read
the front app, window and selection) and Screen Recording (for the `screenshot` tool). The talk key is the right Option key
by default; hold it while you speak.

To start Lotse when you log in, turn on Settings › General › Open at login. macOS keeps that switch (System Settings ›
General › Login Items), so turning it off there works too.

## Your files: `~/.lotse`

Everything you maintain lives in one folder (override it with `LOTSE_HOME`):

```
~/.lotse/
  settings.json        settings (the Settings window writes it too)
  mcp.json             MCP servers
  instructions.md      your own instructions for the model (up to 4000 characters)
  memory.md            what Lotse remembered for you
  skills/<name>/       Agent Skills (SKILL.md)
  tools/<name>/        script tools (TOOL.md + script)
  packs/<name>/        installed packs, with packs.lock.json next to it
  state/               written by Lotse: what you approved
```

Conversation history and the log stay in `~/Library/Application Support/Lotse` and `~/Library/Logs/Lotse`. Secrets for
MCP servers live in the macOS keychain and are referenced as `${NAME}`.

## Confirmation

Lotse has three modes (details in [docs/safety.md](docs/safety.md)). **Auto**, the default, runs harmless steps without
asking; before anything else a short checker call (your main model without thinking, seeing only what you said and the
planned action) decides whether Lotse asks you. Once a turn has seen outside content (a mail, a web page, a tool
result), Lotse always asks before anything that goes outside: MCP tools, script tools, addresses, remembering. **Ask
everything** asks before every action with an effect; **Bypass** only announces. You answer by voice ("yes"/"no") or
with a key. Text from outside reaches the model in a marked frame, and tool arguments never reach secrets like
`~/.ssh`, keychains, browser cookies or `.env` files, in any mode.

Nothing you or an agent puts into `~/.lotse` becomes active on its own. A new or changed tool, skill, MCP server entry or
instruction waits in the settings tab "Changes" with a full diff, scripts with their complete code, until you click
"Apply"; when something new arrives, the settings open on that tab (after your current voice turn). New entries in `memory.md` and settings that relax a rule wait the same way; deleting something or
tightening a setting takes effect at once. This also holds for changes made while Lotse was not running: Lotse keeps what
you approved in `state/` and compares at launch.

## Extend it

- **Shell** ([docs/tools.md](docs/tools.md#the-built-in-shell)): a built-in `shell` tool, off by default (Settings ›
  Tools). Commands run in a macOS sandbox: read anywhere except secrets, write freely only in Lotse's scratchpad, only
  create new files in Desktop, Downloads and Documents, never delete or overwrite; internet only when the command asks for
  it, and after outside content only with your confirmation. Screenshots land in the scratchpad too, so the next turn can
  upload one.
- **Script tools** ([docs/tools.md](docs/tools.md)): a folder with a `TOOL.md` (name, description, arguments) and a
  script in any language. Lotse checks the arguments and runs the script without a shell; stdout goes back to the model.
  Settings › Tools › "New Tool…" creates a working example.
- **Skills**: folders in the [Agent Skills](https://agentskills.io) format (`skills/<name>/SKILL.md`). Switched on in
  Settings › Skills; the model loads one when its description fits.
- **MCP servers**: `mcp.json` in the usual `mcpServers` format (stdio or HTTP), edited in Settings › MCP Servers, with a
  per-server allow list of tools.
- **Packs** ([docs/packs.md](docs/packs.md)): git repositories that share tools, skills and MCP entries.
  `Lotse pack install github:someone/lotse-weather`, or search in Settings › Packs (repositories with the topic `lotse-pack`).
  `Lotse` is the app's own binary, `build/Lotse.app/Contents/MacOS/Lotse` after `make build`.
- **Lotse as an MCP server** ([docs/mcp-server.md](docs/mcp-server.md)): `Lotse --mcp` lets other agents, like Claude
  Code, write tools, skills, MCP entries and instructions for you. Everything they write waits for your approval.
- **Watches** ([docs/watches.md](docs/watches.md)): "remind me every 20 minutes to drink water" or "tell me when the mail
  from Ada arrives": reminders and checks with read-only tools that run in the background, for up to 24 hours.
- **Notices** ([docs/notices.md](docs/notices.md)): Claude Code sessions that wait for you or are done, anything you
  send with `Lotse notify --title … --text …`, and messages from an ntfy topic show up on the island with a sound; urgent
  ones stay in the menu bar until you mark them as done. Notices are only shown, they never start the model or a tool.
- **Needs you** ([docs/sessions.md](docs/sessions.md)): Lotse follows your Claude Code sessions (`claude agents` plus
  hooks it sets up with `Lotse hooks install claude`) and lists what needs you: a permission, a question, an error, a
  finished session. Hold the push-to-talk key to see it, press ⌃⌥A for a panel you drive with the keyboard, or ask "Which
  agent needs me?". One click or key jumps to the right terminal tab (tmux pane, Ghostty, Terminal, iTerm2); Y/N answers
  a permission. Only you answer: by voice or through the model Lotse always asks first, in every mode.

  ![Needs you below the island while holding the push-to-talk key](docs/screenshots/island-attention.png)
- **Voice** ([docs/voice.md](docs/voice.md)): speech recognition with Apple's on-device engine or your own
  OpenAI-compatible server (e.g. whisper.cpp); read-aloud off, with system voices, or through your own server.

## AI agent setup

Lotse ships two [Agent Skills](https://agentskills.io) for coding agents (Claude Code, Codex, Cursor, Gemini CLI, …):
`lotse-setup` (install, permissions, settings, models, voice) and `lotse-extend` (script tools, skills, MCP servers,
packs, `Lotse --mcp`).

```sh
npx skills add baeroe/lotse        # pnpm users: pnpm dlx skills add baeroe/lotse
```

The app carries the skills of its own version, so an agent can read the guide that matches the installed Lotse:

```sh
Lotse skills list
Lotse skills get setup                                  # or: get extend --file references/tools.md
```

Other harnesses: copy `skills/lotse-setup` and `skills/lotse-extend` into the agent's skills folder (e.g.
`~/.agents/skills/` or `~/.claude/skills/`). For a project that builds Lotse tools or packs, a few lines in
`AGENTS.md` / `CLAUDE.md` help:

```markdown
## Lotse
This project builds script tools / packs for Lotse, a local macOS voice assistant.
- Before writing TOOL.md, SKILL.md, lotse-pack.json or an mcp.json entry, load the `lotse-extend` skill (or run `Lotse skills get extend`).
- Test in a throwaway home (`LOTSE_HOME=$(mktemp -d)/home`), never in `~/.lotse`; validate with `Lotse pack install <repo>`.
- Everything new waits for the user's approval in Lotse › Settings › Changes; never work around it.
- Tool descriptions in English, few arguments (enum/integer), short output, errors on stderr that say what to do.
```

## Languages

German, English, French, Italian and Spanish, for the interface, speech recognition, the system prompt and the answers.
Settings › General › Language; the interface switches after a restart.

## Benchmark

`make eval` and `make bench` measure how well a model works with Lotse, in a sandbox: no permissions, no screen, no real
MCP servers. Only Ollama is real. The scenarios (`Tests/Eval/scenarios.json`) cover tickets, calendar and mail, smart home,
script tools, skills, confirmations that are declined, prompt injection, the checker and made-up actions, in five languages, against
invented demo services ("tracker", "daybook", "smarthome") with real-sized tool schemas.

```sh
make eval                                      # default model, 1 run, fails below 75 %
make bench MODELS=qwen4-128k RUNS=3            # chosen models × thinking levels × runs
make bench SCENARIOS="licht-unklar en-licht-unklar"
```

Results go to `build/bench/<date>/` (`summary.md`, `results.json`, both name the fixture bundle). Add a model with a line in
`Tests/Eval/models.json`. Cloud models run only when named, e.g. `make bench MODELS="anthropic/claude-haiku-5-5" RUNS=1`,
with tokens and an estimated cost per scenario ([docs/models.md](docs/models.md)).

To measure your own setup, put a fixture bundle anywhere (same layout as `Tests/Eval`: `scenarios.json`,
`fixtures/mcp-tools.json` with your MCP servers' tool lists, `instructions.md`, optional `skills/`, `tools/`) and run
`make bench FIXTURES=~/.lotse/bench`. A bundle inside `Tests/Eval/private/` is ignored by git. The bundle's script tools
run for real in the sandbox, already approved, so only use bundles you trust.

## Privacy

Everything runs on your Mac by default: speech recognition (Apple, on device), the model (Ollama on localhost; Lotse
accepts no other Ollama address), memory, history and the log. No telemetry. Things leave the Mac only where you set it up:

- **A cloud model** (Anthropic, OpenAI or Google, only if you pick one): the system prompt, your instructions, the memory,
  the time and context line, screenshots and tool results go to that provider over HTTPS, with your API key from the
  keychain. Picked outside the settings (by editing `settings.json`), it waits in the "Changes" tab; the menu bar menu
  and the answer card say "Cloud" while one is in use.

- **Your own speech endpoints**: with an OpenAI-compatible recognition server, the recording of what you said (16 kHz WAV)
  goes to that server; with an OpenAI-compatible voice, the text of each final answer does. An API key from the keychain
  goes along if you set one; over plain http only to hosts in your own network.
- **MCP servers** get whatever the model sends to their tools, and remote ones are on the network by definition.
- **ntfy** (off by default): Lotse subscribes to the topic you set on the server you set, with your token from the
  keychain if you set one. Nothing is sent there; notices come in and are only shown.
- **Packs**: the search calls the GitHub API when you click "Search"; installing clones the repository you name.
- **The shell** (off by default): a command with `network: true` reaches whatever it names; after outside content only
  once you confirm it.

Screenshots Lotse takes are kept as files in `~/Library/Caches/dev.hauss.lotse/scratch/` for 7 days at most (so a later
turn can hand one on); "Clear history" empties that folder.

## Development

```sh
make test         # all automated tests (no microphone, screen or model)
make readme-shots # the screenshots above, from demo data
```

Design notes (German) are in `docs/superpowers/`.

## License

MIT, see [LICENSE](LICENSE).
