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

1. **Free**: reading, skills, MCP tools you allowed with "Yes, always", script tools with `confirm: never`, and MCP tools
   marked read-only, as long as the turn has not seen outside content.
2. **Announced**: opening an app, the settings, saving a screenshot, watches, script tools with `confirm: announce`,
   and opening an address you named yourself.
3. **Ask, without checker**: after outside content, everything that goes outside: every MCP tool (also read-only ones,
   since the server may pass the arguments on), every script tool, opening an address, remembering.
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

- folders: `~/.ssh`, `~/.gnupg`, `~/.aws`, `~/.config/gh`, `~/.mcp-auth`, `~/Library/Keychains`, `~/Library/Cookies`,
  Safari's cookie folder, and `state/` in Lotse's home,
- the file `~/.netrc`,
- browser files under `~/Library`: `Cookies`, `Login Data`, `Web Data` (Chrome and friends), `cookies.sqlite`,
  `logins.json`, `key4.db` and similar (Firefox), `Cookies.binarycookies` (Safari),
- anywhere, by name: `.env*`, `*.pem`, `*.key`, `id_*`.

Lotse checks every text argument of MCP and script tools that looks like a path (starts with `/`, `~`, `$HOME` or
`file://`, or is a relative path; one line, at most 1024 characters). Paths are resolved first: `~`, `$HOME`, `..`, symbolic
links, upper and lower case. A hit returns an error to the model and shows up as "protected location" in the run receipt.

Limit: a folder above a protected place (like `~`) is allowed as an argument; what a script then reads on its own is not
checked.
