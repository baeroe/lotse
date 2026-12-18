# settings.json reference

`~/.lotse/settings.json` (or `$LOTSE_HOME/settings.json`). Lotse creates it with defaults on first start and watches
it while running. Every field is optional; a missing field takes its default, unknown keys are ignored. A file that
does not parse (or breaks a rule such as a non-local `ollamaURL`) is not applied: Lotse keeps the settings it had.

**Relaxation** in the table means: changed from outside the app, the new value waits in Settings › Changes and the
previously approved value stays in effect until the user clicks "Apply" (also if the file was edited while Lotse was
not running). Everything else applies as soon as the file is saved.

## Fields

| Field | Type, allowed values | Default | Relaxation? |
|---|---|---|---|
| `model` | `{"provider": "ollama"\|"anthropic"\|"openai"\|"google", "id": "<model id>"}` | `{"provider": "ollama", "id": "qwen4-128k"}` | Yes when it switches to a cloud provider or to another cloud model; back to Ollama applies at once |
| `ollamaURL` | URL on `127.0.0.1`, `localhost` or `::1` only | `http://127.0.0.1:11434` | - (other hosts are refused) |
| `think` | `"false"`, `"low"`, `"high"` in the app; `"medium"`, `"true"` from the file | `"low"` | No |
| `keepAlive` | Ollama `keep_alive` duration, e.g. `"30m"`, `"2h"` | `"30m"` | No |
| `pushToTalkKey` | `{"keyCode": <int>, "modifiers": <int>}` or a legacy name | `{"keyCode": 61, "modifiers": 0}` (right Option) | No |
| `language` | `"de"`, `"en"`, `"fr"`, `"it"`, `"es"` (`"de-DE"` etc. read as `"de"`) | first supported system language, else `"en"` | No |
| `announceMs` | Milliseconds Lotse pauses when it announces an action | `500` | No |
| `maxSteps` | Model calls per turn before Lotse stops ("steps used up") | `25` | No |
| `trace` | `true`/`false`: write the trace log | `true` | No |
| `approvals.level` | `"normal"` or `"noQuestions"` (legacy `"unrestricted"` reads as `"noQuestions"`) | `"normal"` | Yes, `normal` → `noQuestions` |
| `approvals.categories` | Map of `mcp`, `openURL`, `memory`, `scriptTools` → `"ask"`\|`"announce"` | all `"ask"` | Yes, `ask` → `announce` |
| `skills` | List of skill folder names that are switched on | `[]` | Yes, adding a name |
| `disabledTools` | List of script tool folder names that are switched off | `[]` | Yes, removing a name |
| `voice.stt.engine` | `"apple"` or `"openai-compatible"` | `"apple"` | Yes when it sets or changes an endpoint URL |
| `voice.stt.url` | Base URL of the recognition server (`http`/`https` with host, no credentials, no query) | `""` | Yes, new or changed URL |
| `voice.stt.model` | Model name sent to the server | `"whisper-1"` | No |
| `voice.stt.interim` | `true`/`false`; absent = on only for hosts in the local network | absent | No |
| `voice.tts.engine` | `"off"`, `"apple"` or `"openai-compatible"` | `"off"` | Yes when it sets or changes an endpoint URL |
| `voice.tts.url` | Base URL of the speech server | `""` | Yes, new or changed URL |
| `voice.tts.model` | Model name sent to the server | `"tts-1"` | No |
| `voice.tts.voice` | Voice name of the server (e.g. `"af_bella"` for Kokoro) | `"alloy"` | No |
| `voice.tts.appleVoices` | Map language code (`"de"`) → identifier of a macOS voice, as picked in the Voice tab; missing = default voice of that language | `{}` | No |
| `voice.tts.rate` | Speaking rate, 0.8-2.0 (clamped) | `1.0` | No (applies even while a new endpoint waits) |

Older files: `models.main` is read as an Ollama model, `speakAnswers: true` as `voice.tts.engine: "apple"`,
`customInstructions` moved to `instructions.md`. Removed keys of earlier versions are ignored.

## Details

### Confirmation levels and categories

- **Normal** (`normal`): Lotse asks before MCP tools (unless "Yes, always" was given for that tool), opening an address
  the user did not name, remembering something, and script tools with `confirm: ask`. Each of these four categories
  can be set to "announce" (`approvals.categories`). Opening an app, saving a screenshot, starting/stopping watches and
  opening Lotse's settings are only announced.
- Once a turn has seen foreign content (web page, mail, tool result, the context line), opening links, remembering and
  every script tool ask again on "Normal", whatever the categories say.
- **No confirmations** (`noQuestions`): everything is only announced.
- Answers: "yes"/"no" by voice in any of the five languages, or a key. No answer within 60 s: nothing is done and the
  model is told the user did not answer.

### Talk key

A single modifier key with side (left/right Option, Command, Control, Shift), `fn`, F1-F20, or a combination with
Command or Control (`{"keyCode": 49, "modifiers": 262144}` is Control+Space). Legacy names: `"rightOption"`,
`"rightCommand"`, `"rightControl"`, `"fn"`. Refused: Esc (cancels), Caps Lock, Return/Enter (confirms questions),
several modifiers alone, keys that type text without Command or Control. Modifier bits: Shift 131072, Control 262144,
Option 524288, Command 1048576. Easiest: General › Talk key › "Record" and press the key.

### Language

One setting for answers, speech recognition, read-aloud voice and the system prompt version (German prompt for `de`,
English for the others). The interface language switches after restarting Lotse.

### Thinking

`think` is passed to Ollama as `false`/`true` or the level string. Recommended with `qwen4-128k`: `"low"` (best result
on Lotse's bench). For cloud models it maps per provider ([models.md](models.md)).

## Examples

Fragments to merge into the existing file.

Switch read-aloud on with Apple voices at a faster rate (applies at once):

```json
{ "voice": { "tts": { "engine": "apple", "rate": 1.2 } } }
```

Ask less for opening links (waits in Settings › Changes until approved):

```json
{ "approvals": { "level": "normal", "categories": { "openURL": "announce" } } }
```

When editing by hand, change only the keys you mean and keep the rest of the file; Lotse writes the whole file again
when something changes in the app.
