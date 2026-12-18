# Voice: speech recognition, read-aloud, custom words

Set in Settings › Voice, or under `voice` in `settings.json` ([settings.md](settings.md) has every field).

| | Engines | Default |
|---|---|---|
| Recognition (`voice.stt`) | `apple` (on this Mac, live text while speaking), `openai-compatible` (own server) | `apple` |
| Read-aloud (`voice.tts`) | `off`, `apple` (system voices, one per language), `openai-compatible` (own server) | `off` |

There is no list of cloud speech providers on purpose: `openai-compatible` means any server speaking the OpenAI audio
API, typically one the user runs locally or in their own network.

## Own server

```json
{
  "voice": {
    "stt": { "engine": "openai-compatible", "url": "http://127.0.0.1:8765", "model": "mlx-community/parakeet-tdt-0.6b-v3" },
    "tts": { "engine": "openai-compatible", "url": "http://127.0.0.1:8765", "model": "mlx-community/Qwen3-TTS-12Hz-1.7B-CustomVoice-8bit", "voice": "ryan" }
  }
}
```

- `url` is the base; Lotse appends `/v1/audio/transcriptions` or `/v1/audio/speech` (a base ending in `/v1` works
  too). Only `http`/`https` with a host, no user name or password, no query.
- Recognition: after the talk key is released, the recording goes up as 16 kHz mono 16-bit WAV (`multipart/form-data`:
  `file`, `model`, `language` from Lotse's language, `response_format=json`); Lotse expects `{"text": "…"}`. Silent
  recordings are not sent. Longest recording about 5 minutes (10 MB).
- Interim text (`voice.stt.interim`): while the key is held Lotse can send the growing recording repeatedly to show
  live text (every ~0.8 s, from 1 s of audio, up to 20 s). Only the final result after release reaches the model.
  Default: on for hosts in the local network, off otherwise (a paid service would bill every pass).
- Read-aloud: Lotse posts `{"model", "voice", "input", "response_format": "wav"}` per sentence (short pieces joined),
  plays parts in order, fetches at most two ahead. Only the final answer is read, without Markdown, at most 4096
  characters. The talk key or Esc stops it.
- `voice.tts.rate` (0.8-2.0, default 1.0) speeds playback up for both engines, pitch kept; no `speed` goes to the server.
- API key (optional): a secret named `LOTSE_STT_KEY` or `LOTSE_TTS_KEY` in Settings › MCP Servers › Secrets (keychain),
  sent as `Authorization: Bearer …`. Over plain `http` it goes only to hosts in the local network (loopback, 10/8,
  172.16/12, 192.168/16, 100.64/10, fc00::/7, `.local`, names without a dot); use `https` for anything else.
- Each request: 30 s limit, no cookies, no redirects. Errors show in the island; nothing goes to the model.
- Use "Test" in the tab: recognition records 3 seconds and shows the text; read-aloud speaks a sample sentence.

### Confirmation

A new or changed endpoint URL written to settings.json from outside is a relaxation: Lotse keeps the previously
approved engine (Apple or off) and asks in Settings › Changes, saying whether the address is unencrypted `http` and
whether an API key goes along. An endpoint set in the Voice tab counts as approved. Back to Apple or off applies at once.

### Example: local mlx-audio server (Apple Silicon)

[mlx-audio](https://github.com/Blaizzy/mlx-audio) serves both endpoints from one process:

```sh
uv tool install 'mlx-audio[server]'                 # [server] brings the HTTP server
mlx_audio.server --host 127.0.0.1 --port 8765        # models are downloaded on first use, then work offline
```

Then the JSON above: recognition with `mlx-community/parakeet-tdt-0.6b-v3`, read-aloud with
`mlx-community/Qwen3-TTS-12Hz-1.7B-CustomVoice-8bit` and voice `ryan` (`vivian` also reads German well).
`mlx-community/whisper-large-v3-turbo-asr-fp16` works for recognition too (slower). `--log-dir <dir>` chooses where
logs go. To keep it running, start it as a launchd user agent with a writable `WorkingDirectory` (otherwise it tries
to create `logs/` in `/`).

Other servers that work: whisper.cpp's `whisper-server … --inference-path /v1/audio/transcriptions` (recognition;
ignores `model`), Kokoro-FastAPI on port 8880 (read-aloud, model `kokoro`, voices like `af_bella`).

## Custom words (`~/.lotse/words.md`)

Speech recognition does not know project keys, names or tool names. List them in `words.md` (or Voice › "Custom
words"):

```text
# Projects
SHOP-59
Ada
Ticketshop 59 → SHOP-59
A -> Ada
```

- UTF-8, one entry per line; blank lines and `#` lines are ignored. At most 1000 entries, 64 KB.
- A plain line is a term: Apple gets all terms as contextual strings; an `openai-compatible` server gets them as the
  `prompt` field, comma-separated, at most 800 characters.
- `heard → wanted` (or `->`) replaces text after recognition, before it reaches the model, the history and the island:
  whole words only, case-insensitive, spaces in `heard` match any whitespace, longest match wins, one pass (no
  chains), first duplicate counts. `wanted` also counts as a term.
- Lines with an empty side, two arrows or no letter/digit before the arrow are ignored (the tab lists them).
- Saved in the tab: applies at once. Edited outside Lotse: waits in Settings › Changes (a replacement could turn "no"
  into "yes"); until then the previously approved list applies.
