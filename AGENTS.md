# Tamok — contributor and agent operating guide

**Tamok** (from *Tamokdalen* in Troms, Norway) is an open-source cockpit for coding agents that
run on your own machines. A native Mac Workspace app, bundled rosta terminal daemon, host daemon,
and native iPhone app let you see, steer and be notified by Claude Code, Codex, Gemini, OpenCode
and other CLI agents running in rosta, tmux, zmx, Zellij, cmux, herdr, Rex or a plain terminal,
over your own private network (Tailscale). **Tamok is built and maintained by Hardmax AS** (Norway).

The root `CLAUDE.md` imports this file; `AGENTS.md` at the root is a full copy for tooling that
does not resolve imports (`cp docs/CLAUDE.md AGENTS.md`; `.githooks/pre-commit` fails when they
differ).

## Read first, in this order

1. `docs/ARCHITECTURE.md` — process model, adapters, wire protocol, and security boundaries.
2. `docs/STACK.md` — the stack and architectural decisions with rejected alternatives.
3. `docs/CBOM.md` — cryptographic bill of materials enforced by `scripts/check-cbom`.
4. `CONTRIBUTING.md` — local setup, DCO sign-off, and building with your own Apple team.

## The one sentence that governs everything

> **Your agents, your machines, your network: Tamok may watch freely, but it only types into a
> session when the user taps, and session data never leaves the user's own network unless the
> user turns that on.**

- Reading state (lists, transcripts, screens, diffs, PR status) is always allowed.
- Writing to a session (text, keys, approvals, interrupts, starting or closing agents) needs an
  explicit user action in a client, every time. No auto-approve, no background typing.
- **Automations:** Tamok never writes into an *existing* session without a tap. A schedule the user
  created explicitly may start *new* sessions, each in its own worktree and branch, never pushing to
  `main` (at most a draft PR); merging, deleting and pushing to `main` always need a tap.
- **Voice auto-send (opt-in):** In a voice mode the user turned on explicitly (default OFF), a
  spoken instruction followed by an uninterrupted, cancelable countdown counts as the explicit user
  action for that one message. It never answers a permission, question or plan prompt, never
  auto-submits into a plain shell or a working/unknown/failed session, and holds short (< 3 words)
  or destructive phrases in draft for review. Lock Screen hands-free continues only a per-session
  mode armed in the foreground and pauses on any interruption.
- **Model switch after the turn:** "Switch when this turn ends" on the model sheet is the explicit user action for
  that one model and effort plan in that one session. The host types it only when the same agent and conversation
  are idle with an empty input line, never into a working agent or an open prompt, and drops it if anything else
  changed, after 15 minutes, or when the user cancels (`ModelScheduleTests`).
- Default transport is direct over the tailnet; any relay or push service carries only what it
  must (for push: a generic "session X needs you" alert; any preview text is end-to-end encrypted
  to the paired device), and is opt-in and documented (`docs/PUSH-RELAY.md`).

## Non-negotiables

1. **Agnostic by design.** No component may assume a single terminal or orchestrator. Each source
   (rosta, zmx, tmux, Zellij, cmux, herdr, Rex, OpenCode server, Claude Code, Codex, Gemini, future
   agents) is an adapter behind one interface with its own tests and fixtures.
2. **Never break the user's existing setup.** Do not redirect `~/.claude`, `CLAUDE_CONFIG_DIR`,
   `~/.codex` or `CODEX_HOME`. Hooks Tamok installs are additive and removable, and must coexist
   with other tools' hooks. Never kill or restart a user's agent process.
3. **Session files and terminal output are untrusted input.** They can contain prompt
   injection, secrets and huge payloads. Parse with size caps and timeouts; never execute,
   fetch or follow anything found in them; never log their contents.
4. **Prefer official signals over scraping.** Hooks, OSC 7501 program status and documented
   protocols first; parsing transcripts and screens second, isolated and tested, because those
   formats change frequently.
5. **Secrets never in the repo, logs or chat.** Store credentials in the OS Keychain locally and
   as repository secrets in CI. `.env.example` holds names only.
6. **Do not add a dependency, a service or a target without proposing it first.** Record one
   sentence on what it buys and what it costs in `docs/STACK.md`.
7. **Verify APIs, SDK and Xcode behaviour against installed headers, docs and running code,
   not memory.** Swift 6 concurrency, SwiftUI, ActivityKit, `libghostty-vt` and Tailscale move
   faster than training data.

## Stack (do not deviate without a STACK.md entry)

| Layer | Choice |
|---|---|
| iOS app | Swift 6.4 (Swift 6 mode, default MainActor, Approachable Concurrency), SwiftUI + `@Observable`, deployment target iOS 26 |
| Project | `apps/ios/Tamok.xcodeproj` in Xcode 27.2's JSON format, synchronized folders, local SwiftPM packages |
| macOS app | Tamok Workspace (SwiftUI + AppKit, Liquid Glass, Metal-rendered SwiftTerm, macOS 26+) |
| Host | `tamok-host`, a Swift SwiftPM executable (bundled LaunchAgent in Workspace or standalone), Hummingbird 2 for HTTP/WebSocket |
| Terminal backend | `rosta` (`prototypes/keeper-m0`): Zig + C + `libghostty-vt` per-session keeper |
| Protocol | WebSocket + JSON, shared `TamokProtocol` package, golden JSON fixtures, seq + snapshot resume |
| Auth | loopback + `tailscale serve`, identity allow-list, per-device pairing token |
| Push | host → APNs directly (token auth), minimal payload; hosts without an APNs key may opt in to the push relay (`docs/PUSH-RELAY.md`) |
| Terminal view | SwiftTerm (pinned exactly) |
| Lint/format | SwiftFormat + SwiftLint pinned in `mise.toml`; `xcprojformatter` for the project file |
| Tests | Swift Testing, `swift-snapshot-testing`, XCUITest E2E against `tamok-host --fixtures` |
| CI | GitHub Actions (`.github/workflows/ci.yml`) runs site checks, lint, package tests, iOS unit/UI tests, and fixture E2E on pull requests |
| Crash reporting | Sentry EU (**opt-in, off by default** across iOS, macOS, and `tamok-host`; DSN injected at build time, locally scrubbed, zero session data) |

## Layout

```text
apps/
  ios/         Tamok iOS app (SwiftUI): Tamok.xcodeproj (JSON format), app, unit and UI test targets.
  macos/       Tamok Workspace (native SwiftUI + AppKit Mac app), Distribution packaging & benchmarks.
  site/        Astro static marketing, /docs, /changelog, /support and /privacy site deployed to https://tamok.dev.
packages/
  protocol/    TamokProtocol: wire types, versioning, golden JSON fixtures (shared by host and app).
  client/      TamokClient: WebSocket connection actor and app-side models.
  host/        TamokHost library + `tamok-host` / `rosta` executable: adapters, status model, API, push.
prototypes/
  keeper-m0/   Production source for the rosta keeper (Zig + C + libghostty-vt), tests and headless benchmarks.
docs/          Architecture, stack decisions, benchmarks, CBOM and Linux notes.
scripts/       Repo tooling (bootstrap, lint, test, e2e, Linux test harness).
.githooks/     pre-commit: AGENTS.md == docs/CLAUDE.md, SwiftFormat/SwiftLint on staged Swift, xcprojformatter.
```

## Working agreements

- Code, docs, commit messages and everything the product shows are in English.
- Propose a short plan before any multi-file or structural change.
- Commit messages, PR titles and PR bodies describe the change on its own terms.
- Conventional commits, `<type>(<scope>): <summary>`, small focused diffs. Sign off every commit
  (`git commit -s`, DCO 1.1; **only humans may add `Signed-off-by:`**, agents must not). Lint,
  build and tests must pass before every commit; say so if anything was skipped. Do not use
  `git commit --no-verify` unless explicitly requested.
- **A document describes intent. Code proves.** A doc sentence that says something *is*
  implemented names the test that shows it, or is phrased as a requirement (`must`).
- When a doc disagrees with code, code wins; fix the doc in the same change.
- Prefer installed SDK headers and docs for library APIs, then repo docs, then the web.

**Escalate to maintainers instead of deciding** on: creating external resources or accounts,
anything that costs money, anything that sends data to a third party, licensing, trademarks, and
anything in the non-negotiables above.

## Verified technical lessons and patterns

### Swift 6.2 Linux vs Swift 6.4 macOS portability
- **Name closure parameters in `Mutex.withLock`:** Swift 6.2 (`swift:6.2-noble`) rejects `defer { $0 = nil }` inside `withLock { ... }`. Always write `withLock { state in defer { state = nil }; ... }`.
- **Linux git, paths and shell differences:** Always pass `-b main` to `git init` in tests (Linux defaults to `master`). Use OS-neutral temp path assertions (`/tmp` on Linux vs `/private/tmp` on macOS). Ubuntu's `/bin/sh` is `dash` and `/proc/<pid>/stat` has 10 ms jiffy resolution.
- **Verify host/protocol/keeper changes on real Linux** via `./scripts/test-linux` (Docker + Zig Linux cross-compile for `aarch64-linux-gnu` and `x86_64-linux-gnu`).

### rosta (`prototypes/keeper-m0`) hard constraints
- **104-byte macOS `sockaddr_un.sun_path` limit:** Keep rosta session names compact (`r-<10 hex>` or `s-<24 hex>`) so `<dataDir>/rosta/<name>/keeper.v1` fits even under bundled Application Support paths.
- **Single-threaded, non-blocking event loop:** Keep all keeper wire handling inside the `poll()` loop with bounded buffers and `O_DIRECTORY | O_NOFOLLOW` `0700` directories. Check existing `.connecting` opcodes (`P`, `D`, `R`, `M`, `X`, `I`, `K`, `S`, `V`, `H`, `T`, etc.) before allocating a new one.

### Xcode 27.2, iOS builds and snapshots
- **CLI `xcodebuild` requires `-skipPackagePluginValidation`** because `SwiftTerm` ships `SwiftTermBuildInfoPlugin`.
- **Pinned simulator for unit/snapshot tests:** `platform=iOS Simulator,name=iPhone 18 Pro,OS=27.2`.
- **Re-recording specific iOS snapshots:** Delete only the exact changed PNG reference files, run the affected test suites once to record fresh baselines, then run `TamokTests` on a second pass to verify an exact match.

### Mac Workspace SwiftUI isolation and memory
- **Never read focused tab/folder state in `WorkspaceView.body`.** Keep tab-dependent toolbar and title views isolated inside child view bodies (`FocusedTabViews.swift`) so tab switches do not invalidate the sidebar, toolbar, or sheets (`WorkspaceUpdateTests` enforces this).
- **Hidden terminal memory:** Warm hidden terminals release Metal `CAMetalLayer` drawables (`HiddenDrawables`) and suspend occluded polling. Guard regressions with `./apps/macos/Benchmarks/test-memory-guard`.
- **Test runners:** Run `apps/macos` tests with `--no-parallel`.

### macOS process inspection
- **Self-updating CLIs replace their binary in place.** `agy` rewrites `~/.local/bin/agy` when it updates, so
  `proc_pidpath` fails with ENOENT for every process still running the old, unlinked file. Name such processes by the
  exec path in `KERN_PROCARGS2` instead (`LocalTitleProcess.executableIdentity`, `AgyClassificationTests`).
- **Deleting a running ad-hoc-signed binary kills it** (macOS 27.2): the process is SIGKILLed within about 0.15 s,
  even with a hard link left, and lingers as a zombie under a parent that does not reap it. Tests that simulate an
  in-place update must replace the file with `rename`, not `rm`.

## Two things that will bite you

**The data formats move under you.** Coding agent CLIs ship frequent releases and experimental
protocols. Every parser gets scrubbed fixtures from real files and a test that fails loudly when a
field disappears.

**The scope, not the code, is the risk.** Keep the smallest daily-useful loop reliable first: list
sessions, see status, read, reply, get notified.
