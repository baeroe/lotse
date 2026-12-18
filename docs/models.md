# Models

Lotse runs a local model through [Ollama](https://ollama.com) by default. Optionally it can use a cloud model from
Anthropic, OpenAI or Google instead, with your own API key. Nothing goes to a cloud provider unless you pick one.

## What leaves the Mac

With a cloud model, everything the model sees goes to that provider: Lotse's instructions (the system prompt), your own
instructions, the memory, the time and context line (front app, window, URL, selection), screenshots and tool results.
Your voice does not: speech recognition stays as configured in Settings › Voice.

## Providers and models

| Provider | Model IDs Lotse knows (first = suggested) | API |
|---|---|---|
| `ollama` | whatever is installed | `http://127.0.0.1:11434` |
| `anthropic` | `claude-haiku-5-5`, `claude-sonnet-5-5`, `claude-opus-5-5`, `claude-fable-5-2` | Messages API, `https://api.anthropic.com/v1/messages` |
| `openai` | `gpt-6.2-sol`, `gpt-6.3-astra`, `gpt-6.1-terra`, `gpt-6-luna` | Responses API, `https://api.openai.com/v1/responses` |
| `google` | `gemini-4-hydrogen`, `gemini-4-neon`, `gemini-4-carbon` | Gemini's OpenAI-compatible API, `https://generativelanguage.googleapis.com/v1beta/openai/` |

Other model IDs of the same provider work too (letters, digits, `.`, `-`, `_`, `:`). Sources (as of 2026-12-17):
Anthropic's model and migration reference; OpenAI's model and pricing pages, API reference, reasoning, function calling,
prompt caching and error code guides (developers.openai.com/api/docs/models, …/pricing, …/guides/…); Google's model list,
pricing and OpenAI compatibility pages (aistudio.google.com/docs/models, …/pricing, …/openai).

OpenAI's GPT-6 tiers, per its model page: Astra is the flagship for the hardest work ($8 / $40 per million tokens in /
out), Sol the everyday model for coding and agents ($2 / $10), Terra fast and efficient, aimed at visual reasoning,
computer use and natural writing ($1 / $5), Luna the most efficient for focused, high-volume tasks ($0.10 / $0.50). Older
IDs (e.g. `gpt-6-sol`, `gpt-6.1-sol`, `gpt-6-astra`, `gpt-6.2-astra`) can be typed into the model field; the bench has
prices for them too.

OpenAI goes over the Responses API (the GPT-6 models refuse function tools with reasoning effort on Chat Completions),
statelessly with `store: false`: Lotse's instructions go in `instructions`, tools as `function` with `strict: false` (as
before; Responses would otherwise switch compatible schemas to strict on its own), tool results as `function_call_output`
with the model's `call_id`, a screenshot from a tool as `input_image` inside that output. Within a turn the response's
`output` items (reasoning with `encrypted_content`, messages with their `phase`, function calls) go back unchanged and in
order; `include: ["reasoning.encrypted_content"]` asks for the encrypted reasoning explicitly. Google stays on Chat
Completions.

Cloud requests go over HTTPS only, without cookies, caches or redirects, with a 120 s limit, and without streaming (one
answer per step; Lotse's answers are short and read aloud at the end). On a rate limit (HTTP 429, not a used-up quota
or spend limit: `insufficient_quota`, `credit_balance_exhausted`, `…_spend_limit_exceeded`) or overload (503/529) the app retries once after at most 5 s (the server's `Retry-After`, else 2 s),
because you are waiting; the bench retries up to five times (`Retry-After`, else 2, 4, 8, 16, 30 s, at most one minute in
all) before it counts the scenario as a provider fault.

With a cloud model the system prompt gets one extra line right after Lotse's rules: at most two short sentences, no lists
or Markdown, details only when asked, and speak to the user directly (never about "the user"). Cloud models answered too
long for speech without it. The prompt for Ollama models stays byte-identical.

## Thinking levels

The thinking setting (Off, Low, High; Medium and On from `settings.json` or the bench) maps per provider:

| Lotse | Anthropic (`output_config.effort`, `thinking`) | OpenAI (`reasoning.effort`) | Google (`reasoning_effort`) |
|---|---|---|---|
| Off | `low`; Sonnet 5.5 `thinking: between_tools`, Haiku 5.5 `thinking: disabled`, Opus 5.5 and Fable 5.2 cannot switch off (adaptive) | `none` where the model has it (Terra, Luna), else `low` (Sol and Astra refuse `none`) | `minimal` (Gemini 4 treats it as low; it cannot switch off) |
| Low | `low` | `low` | `low` |
| Medium, On | `medium` | `medium` | `medium` |
| High | `high` | `high` | `high` |

`gpt-6-luna` always gets `none` (kept from Chat Completions, where it only called tools that way; the bench measured it
there). Anthropic models never get a forced
`tool_choice` or a thinking budget; Sonnet 5.5, Opus 5.5 and Fable 5.2 send the server-side fallback for policy refusals
(`fallbacks: "default"`, beta `server-side-fallback-2026-07-01`), Haiku 5.5 has none.

Anthropic requests use prompt caching: breakpoints on the last tool, the system prompt and the newest user message. The
system prompt and the tool list stay byte-identical across turns; the time and context line is part of the user message.
Thinking blocks go back unchanged within a turn.

## Choosing a model

Settings › General › Model: pick the provider, then a model (a known ID from the list or any other ID of that provider),
and set the provider's API key right there (stored in the keychain, never shown again; "Replace" and "Delete" next to
it). The sentence under the section says what leaves the Mac. Picked in the tab, it applies at once.

`settings.json` stores the choice as `"model": {"provider": "anthropic", "id": "claude-haiku-5-5"}`; files without it
(or with the old `"models": {"main": …}`) load as Ollama. A cloud model set or changed from outside (an editor, a script,
the Lotse MCP server) is a relaxation like a new speech endpoint: until you press "Apply" in Settings › Changes (which
names provider and model), the previous model stays in effect. Switching back to Ollama applies at once. While a cloud
model is in use, the menu bar menu shows "Cloud model: Anthropic · claude-haiku-5-5" and the answer card in the island
"Cloud · Anthropic". A missing or rejected key, rate limits and overload show up as an error in the island; nothing falls
back to another provider.

## API keys

Keys live in the macOS keychain, service `dev.hauss.lotse`, one account per provider:

| Provider | Account |
|---|---|
| Anthropic | `ANTHROPIC_API_KEY` |
| OpenAI | `OPENAI_API_KEY` |
| Google | `GEMINI_API_KEY` |

The easiest way is Settings › General: pick the provider, paste the key into "New key" and press "Set". In Terminal, copy
the key first, then (it reads the clipboard, so the key ends up neither in your shell history nor on screen, and empties
the clipboard afterwards):

```sh
security add-generic-password -U -s dev.hauss.lotse -a OPENAI_API_KEY -w "$(pbpaste)" && pbcopy < /dev/null
```

Do not use the interactive `-w` without a value: its prompt silently cuts the input to 128 characters, and OpenAI project
keys are about 164.

Delete it with `security delete-generic-password -s dev.hauss.lotse -a ANTHROPIC_API_KEY`. Keys never go into
`settings.json`, the log, the trace, error messages or bench results.

## Bench

`make eval` always uses the local default model. Cloud models run in `make bench` only when you name them, with the
provider prefix or the name from `Tests/Eval/models.json`:

```sh
make bench MODELS="anthropic/claude-haiku-5-5 openai/gpt-6.2-sol google/gemini-4-hydrogen" THINK=Niedrig RUNS=1
```

The bench takes the key from the environment first (`ANTHROPIC_API_KEY=… make bench …`), then from the keychain. A cloud
model without a key is skipped, like an Ollama model that is not installed. A rejected key (401/403), a used-up quota (429
`insufficient_quota`), an unknown model (404) or another HTTP error before the model answered anything ends that model's
runs right there. Either way `summary.md` (also printed on stdout) has one line `Übersprungen: …` or `Abgebrochen: …` with
the model and the reason. Model IDs without prefix (`gpt-6-sol`) get their provider, and a model named in `MODELS` runs at
the levels in `THINK` even if its `models.json` entry lists others. There is no
preloading or warm-up for cloud models. `results.json` and `summary.md` record tokens (cached and, for Anthropic and OpenAI, cache
writes), latency and an estimated cost per scenario run from the price table in `Sources/LotseBench/Pricing.swift`
(prices per million tokens as of 2026-12-17):

| Model | Input | Cached input | Cache write | Output |
|---|---|---|---|---|
| `claude-haiku-5-5` (≤ 100K prompt) | $0.10 | $0.01 | $0.125 | $0.50 |
| `claude-sonnet-5-5` | $2 | $0.10 | $2.50 | $10 |
| `claude-opus-5-5` | $4 | $0.20 | $5 | $20 |
| `claude-fable-5-2` | $8 | $0.20 | $10 | $40 |
| `gpt-6.2-sol`, `gpt-6.1-sol` (≤ 272K) | $2 | $0.10 | $2.50 | $10 |
| `gpt-6-sol` (≤ 272K) | $2 | $0.20 | $2.50 | $10 |
| `gpt-6.3-astra`, `gpt-6.2-astra` (≤ 272K) | $8 | $0.40 | $10 | $40 |
| `gpt-6-astra` (≤ 272K) | $10 | $1 | $12.50 | $50 |
| `gpt-6.1-terra` (≤ 272K) | $1 | $0.05 | $1.25 | $5 |
| `gpt-6-luna` (≤ 272K) | $0.10 | $0.01 | $0.125 | $0.50 |
| `gemini-4-hydrogen` | $1.50 | $0.075 | – | $7.50 |
| `gemini-4-neon` | $3 | $0.15 | – | $15 |
| `gemini-4-carbon` | $4 | $0.20 | – | $20 |

A refused request, a cut-off answer or another HTTP error counts against the model; a missing or rejected key, a used-up
quota, rate limits and overload (after the retries) count as a provider fault (like Ollama being down) and are not scored.
