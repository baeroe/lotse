# Models

Lotse runs a local model through Ollama by default. A cloud model from Anthropic, OpenAI or Google is an opt-in with
the user's own API key. Nothing goes to a cloud provider unless one is picked.

## Local (Ollama)

- Ollama must run on this Mac; Lotse accepts only a loopback `ollamaURL` (`127.0.0.1`, `localhost`, `::1`).
- The model needs tool calling and a large context. Create a variant with `num_ctx` (Ollama's default 4096 is far too
  small; the first request alone is about 16 500 tokens):

  ```sh
  ollama pull qwen4
  printf 'FROM qwen4\nPARAMETER num_ctx 131072\n' > Modelfile
  ollama create qwen4-128k -f Modelfile
  ```

  The same recipe works for any other model: `FROM <model>` plus `PARAMETER num_ctx 131072`, then pick the new name.
- Pick it in Settings › General › Model (lists installed models; "not installed" marks a missing one) or
  `"model": {"provider": "ollama", "id": "qwen4-128k"}` in settings.json.
- Recommended: `qwen4-128k` with thinking **Low** (best result and fast answers on Lotse's bench; thinking Off was
  clearly worse). `keepAlive` (default `30m`) keeps the model loaded; Lotse preloads and warms it at start.

## Cloud (opt-in)

| Provider | `provider` | Known model ids (first = suggested) | Keychain account for the API key |
|---|---|---|---|
| Anthropic | `anthropic` | `claude-haiku-5-5`, `claude-sonnet-5-5`, `claude-opus-5-5`, `claude-fable-5-2` | `ANTHROPIC_API_KEY` |
| OpenAI | `openai` | `gpt-6.2-sol`, `gpt-6.3-astra`, `gpt-6.1-terra`, `gpt-6-luna` | `OPENAI_API_KEY` |
| Google | `google` | `gemini-4-hydrogen`, `gemini-4-neon`, `gemini-4-carbon` | `GEMINI_API_KEY` |

- Other ids of the same provider work too: letters, digits, `.`, `-`, `_`, `:`, at most 100 characters.
- Set the key in Settings › General › Model (stored in the macOS keychain, service of the Lotse app, never shown
  again; "Replace"/"Delete" next to it). Never put a key into settings.json or any file.
- What leaves the Mac with a cloud model: the system prompt, the user's instructions, memory, the time and context
  line (front app, window, URL, selection), screenshots and tool results. Speech recognition stays as configured.
- Picked in the app: applies at once. Set in settings.json from outside (an editor, a script, an agent): a
  relaxation; the previous model stays in effect until the user clicks "Apply" in Settings › Changes, which names
  provider and model. Switching back to Ollama applies at once.
- While a cloud model is in use the menu bar shows "Cloud model: <Provider> · <id>" and the answer card says "Cloud".
- HTTPS only, no streaming, 120 s limit; one retry after a rate limit or overload (not after a used-up quota).
- With a cloud model, every step of a watch check is one paid request.

### Thinking levels per provider

| Lotse `think` | Anthropic | OpenAI (`reasoning.effort`) | Google (`reasoning_effort`) |
|---|---|---|---|
| `false` (Off) | `low`; Sonnet 5.5 thinks between tools, Haiku 5.5 thinking disabled, Opus 5.5 / Fable 5.2 cannot switch off | `none` where the model has it, else `low` | `minimal` |
| `low` | `low` | `low` | `low` |
| `medium`, `true` | `medium` | `medium` | `medium` |
| `high` | `high` | `high` | `high` |

On Lotse's demo bench (2026-12-17) no cloud model beat `qwen4-128k` on Low; if a cloud model is wanted, Sonnet was the
sensible choice.
