# Watches: reminders and background checks

A watch keeps running while you do other things. Ask for it in your own words:

- "Remind me to drink water every 20 minutes." → a **reminder**: no check, Lotse just tells you at every interval.
- "Tell me when the mail from Ada about the invoice arrives, check every 5 minutes." → a check **until** the first hit:
  Lotse looks with its tools at every interval, tells you once and stops.
- "Tell me about every new ticket in SHOP, every 15 minutes." → a check that reports **every** new hit and keeps going.

The model decides the kind and the end once, from what you said. After that only the clock and the count decide.

## When a watch ends

- At the time you named ("until 6 pm", "until 18:30"; a time that has passed today means tomorrow).
- Without an end: a check *until* the first hit stops after 2 hours; reminders and *every* checks stop at 23:00 (or at
  23:00 the next day if fewer than two runs fit until then).
- After a number of reminders or hits, if you named one ("remind me three times").
- When you stop it: say "stop the water reminder", click "Stop" on its message, or use the menu bar › Watches.
- When you quit Lotse. Watches are not saved; after a restart there are none.
- A check that fails three times in a row ends with a short note.

Limits: a watch lives at most 24 hours, and at most 10 run at the same time.

## What you see and hear

When a reminder is due or a check finds something, the island shows the watch's name and the message, with a "Stop"
button, and closes after the usual reading time. With read-aloud on, Lotse reads the message. If you are talking to Lotse
at that moment, the message waits until the island is free.

The message also goes into the conversation as Lotse's own line, so you can follow up: "yes, create the ticket for it".

A check *until* the first hit that ends without finding anything says so ("Watch … ended, nothing found."). Reminders and
*every* checks end quietly.

The menu bar shows "Watches (N)" while any run: each with its kind, next run and end, a "Stop" item each and "Stop all".

## How a check runs

Each check is a short background turn with the same model and system prompt, plus a note that it is a background check.
It gets the check text, the current time and, for *every* checks, the hits it already reported. It may only use tools
that read, and never:

- `screenshot` (nobody is watching the screen),
- tools that change something,
- tools that would ask you first or need the checker. In "Auto" read-only MCP tools (`readOnlyHint`) and read-only script
  tools stay available, also after the check has read outside content. In "Ask everything" every MCP tool without "Yes,
  always" asks, so it is left out. In "Bypass" all reading tools are available.

The check ends by calling an internal tool with "found" or "not found"; Lotse reads that, not free text. A check has at
most 6 steps and 90 seconds. Checks run one after another, never during your own turn (a running check is stopped when you
press the push-to-talk key and runs again afterwards), and a check that is due while another runs waits; missed runs are
skipped, not caught up.

With a cloud model, every step of a check is one request to the provider (and costs accordingly).

## Tools

| Tool | What it does |
|---|---|
| `watch_start` | `kind` (until, every, reminder), `title`, `check` (until/every), `message` (reminder), `interval_minutes` (1–1440), optional `ends_at` (HH:MM or ISO date-time) and `max_count` |
| `watch_list` | Active watches with id, title, kind, interval, next run and end |
| `watch_stop` | `id`, `title` (case-insensitive) or `all: true` |

While watches are active, every request you make carries a short line with them, e.g.
`[Watches: "Water" (w1) reminder every 20 min until 23:00]` (German: `[Wachen: …]`), so "stop the water" reaches the
right watch without a lookup.

Starting and stopping are only announced, like opening an app. The trace (`make trace`) has a `watch` line for every
start, reminder, check (duration, tokens, result), stop and end, and a `receipt` line per check (watch, model, approval
level, result), like every turn of yours.
