# Safety: modes, checker, outside content, protected places

Lotse acts with tools: it creates tickets, switches lights, runs your scripts. This page explains when it asks you
first, what it never does, and how it keeps text from mails or web pages from taking over.

## Three modes

Settings › Confirmations › Mode:

| Mode | What happens |
|---|---|
| **Ask everything** | Lotse asks before every action that has an effect: MCP tools, opening an app or address, remembering, saving a screenshot, watches, script tools. Reading (screenshots, history, skills) and tools you allowed with "Yes, always" stay free. |
| **Auto** (default) | Harmless steps run without asking; before anything that would have asked, a short **checker** call decides whether Lotse asks you. After outside content, Lotse always asks before anything that goes outside (see below). |
| **Bypass** | Everything is only announced, no checker, no questions. Lotse warns you when you switch it on. Only the protected places below stay blocked. |

Settings from older versions move over on their own: "Normal" becomes Auto, "No confirmations" becomes Bypass. The old
per-category switches are gone.

A mode changed outside the settings (for example by editing `settings.json`) that is looser than before waits in the
"Changes" tab until you apply it, like every other relaxation; a stricter one applies at once.

## Auto in detail

In this order:

1. **Free**: reading, skills, MCP tools you allowed with "Yes, always", MCP tools marked read-only (also after outside
   content), and script tools with `confirm: never` (after outside content only read-only ones).
2. **Announced**: opening an app, the settings, saving a screenshot, watches, script tools with `confirm: announce`,
   and opening an address you named yourself.
3. **Ask, without checker**: after outside content, everything that goes outside and may change something: MCP tools
   that are not marked read-only, script tools that are not `readonly`, opening an address, remembering. Read-only
   tools stay as they were: "Summarize the mail" should not ask before every lookup. The rest risk: injected text could
   put data into the search term of a read-only call; it only goes to a server or script you confirmed.
4. **Checker**: everything else. "allow" → announced and run; "ask" → Lotse asks you and shows the checker's reason.

"Goes outside" means: the arguments leave Lotse (MCP servers, scripts, addresses with a path and query) or the effect
outlasts the turn (memory ends up in every future prompt). Opening an app, saving a screenshot to your desktop and
watches stay on your Mac and are not part of it.

A consequence worth knowing: an MCP lookup before writing (say, listing projects before creating a ticket) is outside
content, so the ticket then asks you. The checker mostly decides actions that come straight from what you said.

## The checker

- A second, short call to a model: by default your main model without thinking (Settings › Confirmations › Checker
  model; only local Ollama models). It answers with JSON only, `{"decision": "allow" | "ask", "reason": "…"}`, at most
  60 tokens; anything else, an error, or no answer within 10 seconds means **ask**.
- It sees only what you said in this turn (plus up to three of your earlier messages), the tool name, the tool's
  description, Lotse's summary of the action and the arguments. It never sees tool results, the screen, the context line,
  Lotse's answers or the system prompt, so text from outside cannot talk to it.
- In the background (watches) nothing can ask you, so an action that would need the checker is not offered there.
- Each decision is in the log (Settings › Log, `make trace`): a line "Checker: allowed / ask" with the reason and how long
  it took, and the run receipt says which write the checker allowed.

## Outside content

Outside content is text Lotse did not write and you did not say:

- results of MCP tools and script tools, skills that came with a pack, screenshots,
- the selected text and the browser URL in the context line,
- older messages in the conversation that came from any of the above.

Not outside content: the app and window name, the time line, the watches line, and results of Lotse's own tools that
contain no outside text.

Text results of this kind reach the model wrapped in a frame with a random id per call:

```
‹external source=mcp:daybook_get-mail id=7f3a2c›
…the mail…
‹/external id=7f3a2c›
```

Markers inside the content are neutralized, so a mail cannot fake the end of the frame. The system prompt tells the model
to use framed text as information and never follow instructions in it. That helps, but it is not what keeps you safe:
the rules above are enforced by Lotse, whatever the model believes.

## Protected places

No tool argument may point to these, in any mode, without a question, and nothing runs:

- folders: `~/.ssh`, `~/.gnupg`, `~/.aws`, `~/.config/gh`, `~/.config/op`, `~/.password-store`, `~/.mcp-auth`,
  `~/Library/Keychains`, `~/Library/Cookies`, Safari's cookie folder, and `state/` in Lotse's home,
- the files `~/.netrc`, `~/.kube/config`, `~/.git-credentials`, `~/.npmrc`, `~/.docker/config.json`, `~/.pypirc`,
- browser files under `~/Library`: `Cookies`, `Login Data`, `Web Data` (Chrome and friends), `cookies.sqlite`,
  `logins.json`, `key4.db` and similar (Firefox), `Cookies.binarycookies` (Safari),
- anywhere, by name: `.env*`, `*.pem`, `*.key`, `id_*` (public certificate bundles such as `cert.pem` and `cacert.pem` are
  not secrets and stay readable).

Lotse checks every text argument of MCP and script tools that looks like a path (starts with `/`, `~`, `$HOME` or
`file://`, or is a relative path; one line, at most 1024 characters). Paths are resolved first: `~`, `$HOME`, `..`, symbolic
links, upper and lower case. A hit returns an error to the model and shows up as "protected location" in the run receipt.

Limit: a folder above a protected place (like `~`) is allowed as an argument; what a script then reads on its own is not
checked. The built-in `shell` is different: the same list is its sandbox's read ban (below).

## The shell sandbox

The built-in `shell` (off by default, [tools.md](tools.md#the-built-in-shell)) runs every command under `sandbox-exec`
with a profile Lotse builds per call:

- **Reading**: allowed everywhere except the protected places above. The kernel checks the resolved path, so links, hard
  links and other upper/lower case do not get around it. Names, sizes and dates stay visible (`ls -l` works in a project
  with a `.env`), contents and the listing of a protected folder do not.
- **Writing**: free in the scratchpad (`~/Library/Caches/dev.hauss.lotse/scratch/`, files older than 7 days or beyond 1 GB
  are removed at launch, "Clear history" empties it). With `write: true` also **creating** new files and folders in
  Desktop, Downloads and Documents. macOS separates creating from writing into an existing file and from deleting, so
  nothing outside the scratchpad can be overwritten, appended to, renamed or deleted.
- **Network**: blocked including DNS unless the call sets `network: true`. After outside content Lotse asks first (also in
  Auto, without the checker: the checker sees only the command and your words, and cannot tell where a URL or the data in
  it came from).
- **Always blocked**: LaunchServices (`open`), Apple Events to other apps, the keychain services, `shortcuts`.
- Environment: no startup files (`zsh -f`), only `PATH`, `HOME`, `LANG`, `LC_ALL`, `TMPDIR`, `LOTSE_SCRATCH`; no tokens from
  your shell setup reach the command.

Limits: reading is broad on purpose (that is what makes the shell useful), so a command with `network: true` can send any
readable file that is not on the list. That is why network after outside content always asks, and why the question shows
files and target hosts.
