# Kimi Code fixtures

One session of the real program, recorded on 21 December 2026: `@moonshot-ai/kimi-code` 2.10.2 from npm on macOS, in a
72 × 30 tmux pane, with the scripted model in `../../kimi-model.py` in place of a real one. No account was used.
`KimiLiveTests` runs the program again and says how.

| File | What it is |
|---|---|
| `wire.jsonl` | The session's record: a plain answer, an approved command, an answered question, an interrupted answer and a `!` command |
| `state.json` | The session's metadata |
| `presence.json` | The marker the process keeps in a session it has open (`presence/<pid>-<uuid>.json`) |
| `*.txt` | `tmux capture-pane -p` of the input box and of the panels that replace it |

Scrubbed: the system prompt, reminders, tool descriptions, folders and the host name. Nothing else is changed.
