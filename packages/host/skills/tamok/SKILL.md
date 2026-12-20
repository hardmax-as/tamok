---
name: tamok
description: List the coding-agent sessions Tamok sees on this Mac, stream read-only session events, and start a new Claude Code, Codex or OpenCode session in a repository, worktree or folder with a brief as its first prompt. Use when the user asks you to start another agent, hand work to a parallel session, or check what sessions run. Needs tamok-host running on this Mac.
---

# tamok

`tamok` is a link to `tamok-host`, installed next to it by `scripts/install-host`. It talks only to the running host on this Mac. Every start is one explicit command, and the host records each start in its audit log as `local-cli`.

## Commands

| Command | What it does |
| --- | --- |
| `tamok ls` | One line per session: id, state, agent, title, folder. |
| `tamok ls --json` | Compact JSON array of current session summaries (read-only, includes `parentSessionId` when linked). |
| `tamok events --json` | Streams one NDJSON line per session transition (`session_added`, `session_updated`, `state_changed`, `session_removed`). Strictly read-only; exits cleanly on `SIGINT` or EOF. |
| `tamok events --json --once` / `--limit N` | Streams one or `N` events and exits cleanly. |
| `tamok targets <folder>` | The terminals that can start a session in that folder (zmx, tmux and others). |
| `tamok start <folder> --agent claude\|codex\|opencode --brief "<text>"` | Starts the agent in a new tab of the first target, with the brief as its first prompt. |
| `tamok start <repo> --agent codex --branch feat/x --parent <session-id> --brief-file brief.md` | Makes a new worktree and branch, validates `<session-id>` is a live local session, starts the worker, and links its `parentSessionId` metadata (never writes to the parent). |
| `tamok attach <session>` | Opens the session in this terminal with its multiplexer's own client. Only tmux sessions for now. |
| `tamok ssh-tunnel <user@host> [--local-port N] [--remote-port N] [--print]` | Validates and prints (`--print`) or opens an opt-in loopback SSH local port-forward tunnel (see `docs/SSH-TRANSPORT.md`). |

- `<folder>` must be a repository root, one of its worktrees, or a folder in the host's catalog. Relative paths are taken from the current directory.
- `--parent <session-id>` links the newly started worker under a live local session in the host's registry (<= 256 printable non-whitespace bytes). It fails clearly if the parent session does not exist and never writes into the parent session.
- `--brief-file -` reads the brief from standard input. A brief is UTF-8 text of at most 64 KiB.
- `--target <id>` picks a target from `tamok targets` instead of the first one.

## Rules

- Start a session only when the user asked for it, and say which folder, agent and brief you used.
- Never put secrets in a brief. It is typed into the new session and stays in that agent's transcript.
- `tamok` never types into an existing session. To continue a running agent, ask the user to do it from the phone or the Mac.
- `tamok ls --json` and `tamok events --json` are strictly read-only and never output terminal contents or secrets.
- `tamok attach` is for a person at a terminal. An agent should not run it.
- Exit status: 0 for success, 1 when the host refused (the message says why), 64 for a usage error, 69 when tamok-host does not answer.
