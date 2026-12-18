# Speech recognition and read-aloud

Lotse turns what you say into text (speech-to-text, STT) and can read the final answer back to you (text-to-speech, TTS). Both are set in
Settings › Voice, or in `~/.lotse/settings.json` under `voice`.

| | Engines | Default |
|---|---|---|
| Recognition (`voice.stt`) | `apple` (on this Mac, live text while you speak), `openai-compatible` (your own server) | `apple` |
| Read-aloud (`voice.tts`) | `off`, `apple` (system voices, one per language), `openai-compatible` (your own server) | `off` |

There is no list of cloud providers on purpose. An `openai-compatible` engine is any server that speaks the OpenAI audio API, typically one you
run yourself in your own network.

## Your own server

```json
{
  "voice": {
    "stt": { "engine": "openai-compatible", "url": "http://whisper.local:8080", "model": "whisper-1" },
    "tts": { "engine": "openai-compatible", "url": "http://kokoro.local:8880", "model": "kokoro", "voice": "af_bella" }
  }
}
```

- `url` is the base address. Lotse appends `/v1/audio/transcriptions` or `/v1/audio/speech`; a base that already ends in `/v1` works too.
  Only `http` and `https` with a host are accepted, without user name or password in the address.
- Recognition: after you release the push-to-talk key, Lotse uploads the recording as WAV (16 kHz, mono, 16 bit) as `multipart/form-data`
  with `file`, `model`, `language` (from Lotse's language setting, e.g. `de`) and `response_format=json`, and expects `{"text": "…"}`. The
  island keeps the last live text until the server answers. Pressing the push-to-talk key again (holding it)
  or Esc cancels the upload. Silent recordings are not sent (no 100 ms stretch reaches an RMS of 0.008, about -42 dBFS). Longest
  recording: about 5 minutes (10 MB).
- Live text (`"interim": true|false` in `stt`, "Live text while speaking" in the Voice tab; default on for servers in your own network,
  off otherwise): while you hold the key, Lotse sends the growing recording to the same endpoint about every 0.8 s (from 1 s of audio, only
  with at least 0.4 s of new non-silent audio, never two requests at once, up to 20 s; after that the last live text stays). Words two
  passes agree on are shown normally, the rest dimmed. Releasing the key cancels a running pass; only the upload after release counts and
  goes to the model. Word-list replacements apply to live text too. The trace has one `stt` line per recording with the number of live
  passes (`interim`).
- Read-aloud: Lotse posts `{"model", "voice", "input", "response_format": "wav"}` and plays the audio it gets back. Only the final answer
  is read, without Markdown, at most 4096 characters; pressing the push-to-talk key or Esc stops it.
- Sentence by sentence: Lotse splits the answer into sentences by the rules of the answer language (abbreviations like "e.g." or "z. B."
  and numbers like "9.30" stay intact; line breaks split too) and sends one request per part. Pieces shorter than 25 characters are joined
  with the next sentence (a short last one with the one before), so there is no request per two-word fragment. The first part plays as
  soon as it arrives; the next ones are fetched one request at a time while it plays, at most two parts ahead. Parts always play in
  order. The push-to-talk key or Esc stops playback and cancels every open request. If a later part fails, Lotse stops after the part
  before it and shows the error in the island. Each part has its own 30 s time limit and 20 MB audio limit.
- API key (optional): add a secret `LOTSE_STT_KEY` or `LOTSE_TTS_KEY` in Settings › MCP-Server › Secrets (macOS Keychain). It is sent as
  `Authorization: Bearer …`. It never goes into `settings.json` or the logs. Over plain `http` the key is only sent to hosts in your own
  network (loopback, 10/8, 172.16/12, 192.168/16, 100.64/10 as used by Tailscale, IPv6 fc00::/7, `.local`, names without a dot); for any
  other `http` address Lotse sends nothing and says so in the island. Use `https` there.
- Every request has a 30 s time limit, sends no cookies and follows no redirects. Errors show up in the island; nothing is sent to the model.
  When read-aloud fails (server down, HTTP error, audio that does not play, also a later sentence), the reason appears under the answer
  while it is still shown, otherwise as an error in the island. Stopping it yourself (push-to-talk key, Esc, a new answer) is no error.
- macOS App Transport Security in Lotse allows plain `http` to `.local` names, names without a dot and every IP address (also public
  ones), for every connection the app makes. Use `https` for anything else.

Examples of servers that work this way:

- [whisper.cpp](https://github.com/ggml-org/whisper.cpp) server: `whisper-server -m models/ggml-large-v3-turbo.bin --host 0.0.0.0 --port 8080 --inference-path /v1/audio/transcriptions`.
  It ignores `model`.
- [Kokoro-FastAPI](https://github.com/remsky/Kokoro-FastAPI): serves `/v1/audio/speech` on port 8880 with model `kokoro` and voices like
  `af_bella`.

## Speaking rate

`voice.tts.rate` sets how fast answers are read, for both engines: `1.0` is normal, allowed are `0.8` to `2.0` (other values are clamped
when loading; files without it read `1.0`). Set it with the slider "Speaking rate" in the tab and try it with "Speak Sample Sentence".

```json
{ "voice": { "tts": { "engine": "openai-compatible", "url": "http://kokoro.local:8880", "rate": 1.2 } } }
```

- Apple: the rate scales the system's default speaking rate (1.0 = default), within what the system allows.
- `openai-compatible`: Lotse plays the audio faster or slower and keeps the pitch. No `speed` field goes to the server (many servers ignore
  it, and applying it twice would be wrong).
- The rate is not a loosening: changed from outside, it applies at once, even while a new endpoint waits for confirmation.

Use **Testen** in the tab: recognition records 3 seconds and shows the text, read-aloud speaks a sample sentence.

## Custom words

Speech recognition knows real words, not your project keys, names or tools. List them in `~/.lotse/words.md` (or in the tab under
"Custom words") so recognition gets them right, and fix what it still gets wrong.

```text
# Projects
SHOP-59
BILL
Ticketshop 59 → SHOP-59
A -> Ada
```

- UTF-8 text, one entry per line. Blank lines and lines starting with `#` are ignored.
- A plain line is a term. Apple's recognition gets all terms as contextual strings (`AnalysisContext.contextualStrings`, tag
  `.general`); an `openai-compatible` server gets them as the `prompt` form field, comma-separated in file order, at most 800 characters
  (a term that no longer fits ends the list).
- `heard → wanted` (or `heard -> wanted`) is a replacement: after recognition, every occurrence of `heard` in the text becomes `wanted`,
  before it goes to the model, the history and the island (Apple's live text too). `wanted` also counts as a term.
  - Whole words only: the characters before and after must not be letters or digits, so `A → Ada` turns "ask A" into "ask Ada" but leaves
    "Ada" and "Anna" alone, and `Ticketshop 59 → SHOP-59` does not touch "Ticketshop 590".
  - Upper and lower case do not matter; spaces inside `heard` match any run of whitespace (`Ticket Shop 59` also matches "ticket  shop 59").
  - One pass from left to right: where several entries match, the longest `heard` wins; replaced text is not replaced again (`a → b` and
    `b → c` turn "a" into "b", not "c"). If the same `heard` appears twice, the first one counts.
- Lines with an empty side of the arrow, more than one arrow or no letter or digit before the arrow are ignored; the tab lists them.
  At most 1000 entries (more are ignored, with a hint) and 64 KB.

Replacements change what reaches the model (a foreign edit could turn "no" into "yes"), so `words.md` is confirmed like
`instructions.md`: what you save in the tab applies at once; a change made outside Lotse waits in Settings › Changes, and until then the
previously confirmed list applies (without any confirmed list: none). Use "Test" in the tab to hear the effect: it uses the saved list.

## Measuring recognition

`make stt-bench` runs the same recordings through Apple's recognition and, with `STT_URL`, through an `openai-compatible` server, each
with and without the folder's `words.md`. It runs the debug binary (`Lotse --stt-bench`) without the app, the microphone or a running
Lotse.

```sh
make stt-bench                                          # synthetic samples, Apple only
make stt-bench STT_URL=http://whisper.local:8080        # plus the server (STT_MODEL=whisper-1 by default)
make stt-bench STT_URL=… NOISE=20                       # with light room noise, 20 dB below the speech
make stt-bench SAMPLES=Tests/STT/private STT_URL=…      # your own recordings
```

- A sample folder holds `<name>.wav` (16 kHz, 16-bit PCM) and `<name>.txt` (what was said) per sample, plus an optional `words.md` in
  the format above. Its terms are the hint for the `+wörter` runs and the technical terms the bench counts. A name starting with
  `en-` (or `fr-`, `it-`, `es-`) sets the language, otherwise `de`. Lines starting with `#` in a `.txt` do not count.
- Apple analyses the file with `SpeechTranscriber` (preset as in the app, contextual strings from `words.md`); the server gets the same
  request as from the app (`language`, `prompt`). Replacements from `words.md` apply afterwards in the `+wörter` runs. One warm-up pass
  per language and engine is not counted.
- Scores: word error rate over all samples (errors / expected words; lower case, without punctuation, letters and digits split, number
  words as digits, so `SHOP-59` and "Shop neunundfünfzig" match), samples without any error, technical terms (terms from `words.md` in the
  expected text that also appear in the result) and latency (median, p90). Apple's time is the analysis of the whole file; in the app
  most of that work happens while you speak. The server's time is upload to answer.
- Output: a line per sample and engine, then `build/stt-bench/<YYYY-MM-DD-HHMM>/summary.md` and `results.json`.
- The synthetic set in `Tests/STT/demo` is generated by `make stt-demo` from `sentences.tsv` (name, `say` voice, words per minute,
  text) with the German and English system voices. Only the TSV and `words.md` are in Git. Synthetic voices are a baseline; your
  own recordings decide.

### Recording your own samples

1. `make stt-record` restarts `build/Lotse.app` with `LOTSE_STT_SAMPLES=Tests/STT/private` (folder via `RECORD=…`, ignored by Git).
   Speak your usual commands with the push-to-talk key, 20 to 30 of them. Each recording is saved as `rec-<time>.wav` (16 kHz mono) plus
   `rec-<time>.txt` with the recognised text as a suggestion. Lotse works as usual meanwhile. Silent recordings are not saved.
2. Open each `.txt`, correct it to exactly what you said and delete the first line `# ungeprüft …`. Until then the bench skips the
   sample. Copy your `~/.lotse/words.md` into the folder to measure your custom words.
3. `make stt-bench SAMPLES=Tests/STT/private STT_URL=…`, then `make run` to restart Lotse without recording.

Lotse.app itself records, started by `open --env` as `make stt-record` does, so it uses the microphone permission it already has (run
from a terminal, macOS would ask for the terminal instead). Nothing in the settings turns recording on.

## Privacy and confirmation

With an `openai-compatible` engine your recording (or the answer text) leaves the Mac. The tab says so in plain words: "Your recording is
sent to <host>."

If `settings.json` is changed from outside Lotse (an editor, a script, another agent) to use a new or different endpoint, Lotse treats it
like any other loosening of its rules: it keeps using the previously confirmed engine (Apple or off) and asks in the window "Approve
Changes". The question says whether the address is unencrypted `http` and whether an API key goes along. This also holds when the file
was changed while Lotse was not running: Lotse keeps the confirmed values in `~/.lotse/state` and compares at launch. Setting the endpoint
in the tab yourself counts as confirmed. Switching back to Apple or off always applies at once.

The trace log gets one line per recording (`stt`) and one per answer read aloud (`tts`, written when reading ends) with engine, host,
duration and status. For `tts` the duration is the time until playback started (with an endpoint: until the first sentence played), the
status `ok`, `stopped` or the error, also when only a later sentence failed. Never text, audio or keys.
