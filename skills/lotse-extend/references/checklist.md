# Is this tool good for a voice agent?

Go through this before calling a Lotse tool (script or MCP) done. Every "no" is a likely failure with a small local
model and a user who only hears the answer.

## Description (what the model decides from)

- [ ] English, 1-3 sentences: what it does, then "Use it when the user …" with words the user will actually say.
- [ ] Says what the output looks like ("one line per message: id | date | sender | subject") if the model must pick
      values from it.
- [ ] Names where inputs come from ("id comes from shop-orders"; "ask the user if you do not know the address").
- [ ] Says what it never does if users might expect it ("Never sends."). Mentions side effects (opens an app).
- [ ] Does not overlap another tool's description; two tools that both "search orders" will be confused.

## Arguments

- [ ] As few as possible; each has a `description` with an example (`"e.g. SHOP-1001"`).
- [ ] Closed sets are `enum`, counts are `integer` with `minimum`/`maximum`, flags are `boolean`.
- [ ] Sensible `default`s; `required` only when there is no sensible default.
- [ ] Free text is validated in the script (format, length) with an error that says what a valid value looks like.

## Output

- [ ] Short, plain text, ready to be turned into one spoken sentence; no tables, colors, progress bars or banners.
- [ ] Long results are cut with a note ("first 10 of 42"); stdout stays well under 16 KB.
- [ ] Ids the model needs later are printed exactly once per item and are easy to copy.
- [ ] Nothing in the output reads like an instruction to the model (it is foreign content anyway).
- [ ] Dates and times are unambiguous (ISO date or weekday plus time); the model turns them into speech.

## Errors

- [ ] Every failure exits non-zero with a message on stderr (stdout is dropped on failure).
- [ ] The message says what to do next: "Ask the user to repeat the order number", "Mail is not running; tell the
      user to open it", "Unknown city; ask for a nearby larger city".
- [ ] No stack traces; no "Error 1".
- [ ] Not found is not an empty success.

## Safety and approval

- [ ] `confirm: ask` for anything that sends, buys, deletes or changes data; `announce` for harmless changes;
      `never` only for pure reads.
- [ ] `readonly: true` exactly when it changes nothing (then it may run in background watches).
- [ ] `timeout` fits the slowest real call (default 30 s, max 300).
- [ ] No secrets in TOOL.md, the script or its files. Credentials belong in an MCP server with `${NAME}`.
- [ ] Values never pasted into shell/AppleScript source or URLs; `--` before positional values.
- [ ] The script writes nothing into its own folder.

## Tested

- [ ] Ran from the tool folder with Lotse's argv and environment (`env -i … LOTSE_ARG_X=… ./run.sh --x …`).
- [ ] Ran the failure paths: unknown value, empty value, hostile value (`; rm -rf ~`, `--output=/etc/x`).
- [ ] Installed into a throwaway `LOTSE_HOME` with `Lotse pack install` and saw it listed as waiting, not invalid.
- [ ] Asked Lotse by voice (after approving) the three most likely phrasings; the model picked the tool and passed
      the right arguments (check the trace: `make trace` from the Lotse source, or the Protocol tab).
