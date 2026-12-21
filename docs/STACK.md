# STACK — decisions and rejected alternatives

**Status: approved 2026-11-27**, including the dependencies Hummingbird, SwiftTerm, swift-snapshot-testing, Sentry, SwiftFormat/SwiftLint via mise. Rows say `approved`; later changes need a new dated entry. Each entry gives the
choice, what it buys, what it costs, what lost, and the evidence. To change a
choice, add the reason here first. Versions are pinned in package manifests and verified against installed SDK headers and fixtures.

## Summary

| Layer | Choice | Version | Status |
|---|---|---|---|
| Client platform | Native iOS app, SwiftUI; deployment target iOS 26 | Xcode 27.2, iOS SDK 27.2 | approved |
| Language and concurrency | Swift 6 language mode, default MainActor isolation, Approachable Concurrency | Swift 6.4.2 | approved |
| App architecture | Plain SwiftUI + `@Observable` models, hand-written client protocols for DI | — | approved |
| Project format | One Xcode project in Xcode 27.2's JSON format, buildable folders, local SwiftPM packages | Xcode 27.2 | approved |
| Host service | Swift 6 SwiftPM executable `tamok-host`, launchd agent | Swift 6.4.2 | approved |
| Host HTTP/WebSocket | Hummingbird 2 + HummingbirdWebSocket (dependency, see entry) | 2.29.0 / 2.8.1 (latest 2026-11-27) | approved |
| Protocol | WebSocket + JSON; shared `TamokProtocol` Swift package; golden JSON fixtures; seq + snapshot resume | v1 | approved |
| Auth and pairing | Host on loopback behind `tailscale serve` (HTTPS on MagicDNS), identity header allow-list + per-device pairing token; `tailscale whois` fallback | Tailscale 1.104.4 | approved |
| Adapters, phase 1 | zmx/SupaCode, herdr, Claude Code (files + command hooks), Codex (files + hooks) | zmx 0.8.1 (bundled), herdr 0.9.5, Claude Code 2.1.332, Codex 0.169.0 | approved |
| Adapters, phase 2+ | rosta (default), tmux, Zellij, WezTerm, kitty, cmux, Rex, OpenCode, Pi, Kimi Code (files, inside any terminal), Orca, Paradev, T3 Code, hook-only plain terminals (16 conformance adapters total) | rosta (bundled), tmux 3.8, Zellij 0.46.1, WezTerm 20240203, kitty 0.51.1, cmux 0.65.2 | shipped |
| Push | Host → APNs directly, token auth (a sandbox and a production .p8 key in the Keychain), generic alert + end-to-end encrypted preview (TAM-30); hosts without the key opt in to the Hardmax relay (TAM-147) | — | shipped |
| Push relay (TAM-147) | Opt-in for hosts without the key: Hardmax-run Cloudflare Worker (in private `hardmax-as/tamok-services`), one SQLite Durable Object per registration (EU), deployed with Alchemy; TypeScript, `bun test`, oxlint/oxfmt | Alchemy 0.94.0, TypeScript 7.0.2, Bun 1.4.2 | live |
| Live Activities, widgets, intents | Phase 4, same APNs sender | — | shipped |
| Terminal view (iOS) | SwiftTerm, pinned exactly, read-only renderer at host columns | 1.99.5 (2026-12-05) | shipped |
| Visual design (iOS) | Fjellglass: Polarnatt/Daggry colour tokens, native Liquid Glass cards, live reeded glass in Metal (runtime-compiled, MTKView), Aurora Crest (D4) icon; Hanken Grotesk + JetBrains Mono bundled (SIL OFL 1.1) | Hanken Grotesk variable (google/fonts 2026-11-27), JetBrains Mono 2.304 | shipped |
| Speech-to-text | Native iPhone keyboard dictation in the editable composer | — | approved |
| Lint/format | SwiftFormat + SwiftLint, pinned with mise, banned-pattern rules; `xcprojformatter` checks the project file | SwiftFormat 0.64.7, SwiftLint 0.65.1 | approved |
| Unit and contract tests | Swift Testing; golden JSON contract tests in `TamokProtocol` | Swift 6.4 | approved |
| Snapshot tests | pointfreeco/swift-snapshot-testing | 1.19.7 | approved |
| E2E | XCUITest against `tamok-host --fixtures` in the Simulator; screenshots as CI artifacts | Xcode 27.2 | approved |
| CI | GitHub Actions (`.github/workflows/ci.yml`) runs site checks, lint, package tests, iOS simulator tests and fixture E2E | — | shipped |
| Signing and releases | Hardmax AS Developer ID / App Store signing and notarization; contributors can sign `rosta` with their own Apple team (`CONTRIBUTING.md`) | — | shipped |
| Crash reporting | Sentry (`sentry-cocoa` static XCFramework in iOS & Mac Workspace; zero-dependency pure-Swift Sentry envelope reporter in `tamok-host` for macOS + Linux portability), DSN injected at build time, off when no DSN or user-disabled; plus Apple Organizer/MetricKit | 9.36.1 (pinned 2026-12-09) | approved (opt-in, off by default) |
| Agent tooling for development | `xcodebuild`/`swift test` loops in `scripts/`; Xcode `mcpbridge` optional locally; no MobileBuildMCP in v1 (sends error reports to Sentry by default) | Xcode 27.2 | approved |
| Licence | Apache-2.0 for everything that runs at the user's; Hardmax-run server parts are proprietary and closed source; DCO; trademark | — | approved |
| Name | **Tamok** (from Tamokdalen, Troms); bundle ID `com.hardmax.tamok`, repo `hardmax-as/tamok` | — | approved |
| TypeScript tooling | Website (`apps/site/`) and the separate private backend services repo (`hardmax-as/tamok-services`): Bun, TypeScript, oxlint/oxfmt, `bun test` | TypeScript 7.0.2, oxlint 1.96.0, oxfmt 0.81.0 | approved |

---

## Inbox surfaces on iPhone (proposed 2026-12-06)

One WidgetKit extension supplies the small and medium inbox widgets, the Control Center inbox button and the Live
Activity. The app and extension share the last inbox summary and session destinations through an App Group. This adds
one signed extension and one shared-container entitlement to provision. Shortcuts read the summary or open a session.

A person starts tracking a paired Mac from its settings on the phone. The direct APNs sender uses the
`liveactivity` push type and a separate activity token. Its payload contains delivery timestamps and the two counts
shown on the Lock Screen. The phone supplies a Mac display name or “Mac”. Widget and Shortcuts session labels use a known agent and, when available, a repository basename. The app resolves opaque session references after opening.

## Client platform: native iOS (SwiftUI), deployment target iOS 26

- **What it buys:**
  - Only a native app gets direct APNs push with lock-screen actions, Live Activities, widgets,
    App Intents, background handling and Keychain storage.
  - It also gets a real native terminal view.
  - Native macOS and iOS experience with low memory overhead and first-class platform APIs.
- **What it costs:**
  - A paid Apple Developer membership.
  - Signing and TestFlight churn.
  - Higher learning curve across a single-language Swift codebase.
- **Deployment target iOS 26:**
  - Targets modern iOS (26+); E2E runs on the iOS 27.2
    Simulator.
  - Target 26 keeps the app open to other users at no cost, because every iPhone that runs iOS 26
    also runs iOS 27 (R1, Claude). Raise it to 27 if an API needs it.
- **Rejected:**
  - **PWA:** the cheapest path (SUPA R13), but no Live Activities, widgets or intents, and weak
    background behaviour; native wins on exactly the features in the brief.
  - **Expo/React Native:** terminal rendering, Live Activities,
    extensions and APNs from the host all mean native modules anyway, and it gives no shared
    types with a Swift host.
  - **Flutter:** same problems, plus a new language.

### Sends that outlive the app: `BGContinuedProcessingTask` (2026-12-21)

- **Choice:** a message with files asks for a `BGContinuedProcessingTask` at the Send tap and keeps uploading over the
  existing connection. `beginBackgroundTask` (about 30 seconds) covers every other send and is the fallback.
- **What it buys:** minutes in the background on a slow network, with the system's own progress view and stop button.
- **What it costs:** one Info.plist key (`BGTaskSchedulerPermittedIdentifiers`, a wildcard under the bundle ID), no new
  background mode, and no guarantee: iOS may refuse or end it, and the Simulator does not run it.
- **Rejected:** a background `URLSession`. It survives suspension, but needs an HTTP upload endpoint on the host with the
  same device authentication, and the text would still have to wait for the app to run again.

## Language and concurrency: Swift 6 mode, default MainActor, Approachable Concurrency

- **Settings:** `SWIFT_VERSION = 6`, `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, and
  `SWIFT_APPROACHABLE_CONCURRENCY = YES` for the app and UI modules. SwiftPM packages set
  `.defaultIsolation(MainActor.self)` explicitly where they hold UI or model code.
  `TamokProtocol` stays nonisolated with `Sendable` value types. The connection client is an
  `actor` that exposes an `AsyncStream`.
- **What it buys:** data races caught at compile time, and single-threaded-by-default code that
  agents write correctly.
- **What it costs:** compiler friction when agents reach for escape hatches.
- **Guard rails:**
  - Ban `@unchecked Sendable`, `nonisolated(unsafe)` and `Task.detached` outside an allowlist,
    with SwiftLint custom rules and a CI grep.
  - Typed throws only at the client boundary (a closed `ConnectionError`).
- **Rejected:** Swift 5 mode or minimal checking (gives up the main safety net).
- **Sources:** Xcode 27 release notes and installed SDK headers.

## App architecture: plain SwiftUI + `@Observable`, protocol-based clients

- **Shape:**
  - one `@Observable` store per host connection, holding sessions and status;
  - views read the store;
  - commands (reply, key, approve) go through a `HostClient` protocol injected via
    `@Environment`;
  - tests swap in a fake client.
- **What it buys:**
  - It is the least ceremony for "a live view of a WebSocket stream plus a few commands".
  - It is the pattern agents write most reliably.
  - Effect-style rigour comes from typed protocol models, injected clients and Swift Testing.
- **What it costs:** no exhaustive TestStore-style testing; discipline is needed to keep side
  effects in the client layer.
- **Rejected:**
  - **The Composable Architecture (TCA):** the closest Effect.ts analogue, and SupaCode uses it.
    But 2.0 is a paid-member beta preview with a full API redesign and no release date, so code
    written today (and by agents trained on 1.x) is headed for a migration. Revisit when 2.0 is
    stable.
  - **swift-dependencies without TCA:** adds an extra dependency for little gain at this size;
    reconsider if DI gets messy.
  - **MVVM with Combine/`ObservableObject`:** superseded by Observation.

## Project format: Xcode 27.2 JSON project + buildable folders + local SwiftPM packages

- **Layout:**
  - `apps/ios/Tamok.xcodeproj`, in the JSON format, with synchronized folders so adding a file
    needs no project edit;
  - the packages `packages/protocol` (TamokProtocol), `packages/client` (TamokClient: WebSocket
    actor, models) and `packages/host` (TamokHost library + `tamok-host` executable).
- **What it buys:**
  - The JSON format is readable and merge-friendly, so agents can edit it, unlike
    `project.pbxproj`.
  - Platform-agnostic packages get a fast `swift test` loop.
  - There is no generator to install.
  - Verified locally (R1 verification):
    - a converted project and a hand-written one both build with synchronized folders and
      local SwiftPM packages;
    - `xcodebuild -convert-project xcproj` works;
    - `xcprojformatter` names any missing key, which makes it a pre-commit check.
- **What it costs:**
  - The project opens only in Xcode 27.2 (Tuist says 27.2+; Apple says 27.0+).
  - The file is not strict JSON (trailing commas, `//` comments), so `jq` cannot parse it; use
    `xcprojformatter`.
  - CI must select Xcode 27.2 on the `xcode-27` image, which defaults to 27.1.
- **Rejected:**
  - **Tuist 4:** strong for large modular apps (caching), and free for open source, but it is
    one more tool and not needed for one app and three packages. Move to it if there are three
    or more app targets.
  - **XcodeGen:** the generated pbxproj loses the JSON benefit.
  - **Pure SwiftPM:** cannot hold the iOS app target, its extensions or UI tests.
- **Sources:** local `xcodebuild -help` and Xcode 27.2 project schema.

## Host service: Swift 6 SwiftPM executable `tamok-host`

- **What it buys:**
  - The same `TamokProtocol` Codable types are compiled into host and app, so the contract is
    checked by the compiler on both sides.
  - The macOS APIs are native: FSEvents, launchd, Keychain (APNs key), `posix_spawn`/PTY.
  - APNs JWT signing comes from CryptoKit (ES256) and HTTP/2 from URLSession, with no extra
    dependencies.
  - It can link libghostty-vt later, as SupaCode and cmux do.
  - One binary to sign and notarise.
  - One shared language (Swift) across host, protocol, client, macOS, and iOS.
- **What it costs:**
  - Existing TypeScript parsers for Claude/Codex/OpenCode must be written natively in Swift rather
    than imported.
- **Rejected:**
  - **Bun/TypeScript + Effect:** the strongest alternative; T3 Code proves an Effect WebSocket
    host for this category. Lost on the shared-types win and on native macOS integration.
  - **Go/Rust:** no decisive advantage; codegen needed for the Swift client.
  - **Extending the Python prototype:** the docs forbid it.
- **Sources:** R2 (Claude) §1; R2 verification note.

## Host HTTP/WebSocket server: Hummingbird 2 (new dependency, proposed)

- **What it buys:**
  - A maintained SwiftNIO server with routing, middleware, WebSocket upgrade and test
    utilities.
  - It is the standard for server-side Swift outside Vapor.
- **What it costs:** two dependencies (hummingbird, hummingbird-websocket) plus SwiftNIO
  transitively.
- **Rejected:**
  - **Network.framework (`NWListener` + `NWProtocolWebSocket`):** zero dependencies, but no
    HTTP routing; pairing and health endpoints would need a hand-rolled HTTP layer, with more
    code for agents to get wrong.
  - **Vapor:** heavier, with more surface than needed.
- **Sources:** R1/R2 verification notes (versions pinned at setup).

## Protocol: WebSocket + JSON, shared `TamokProtocol` package, seq + snapshot resume

- **Design:**
  - `hello{protocolVersion, deviceId, lastSeq?}` gets a reply of either `snapshot{seq, …}` or
    the deltas replayed from a bounded ring buffer. Every server event carries a monotonic `seq`.
  - The session list subscribes to status only. Transcript and terminal streams are opt-in per
    open session.
  - Terminal output is coalesced (≥ 50 ms) and drops to a snapshot when a client's queue
    exceeds its cap.
  - Writes are request/response with an idempotency key.
  - Integer `protocolVersion`, additive fields; unknown majors are rejected.
  - Golden JSON fixtures in `packages/protocol/Fixtures/` are decoded and round-tripped by both
    the host's and the app's tests.
- **What it buys:**
  - One bidirectional channel.
  - Instant updates without polling.
  - Cheap reconnects after the app was backgrounded.
- **What it costs:** a hand-maintained Codable schema (mitigated by golden fixtures and contract
  tests).
- **Rejected:**
  - **SSE:** needs a second channel for input.
  - **gRPC/Connect:** HTTP/2 and toolchain weight for no gain on a tailnet.
  - **OpenAPI + swift-openapi-generator:** made for request/response, not event streams.
  - **Polling:** the prototype's main weakness.
- **Sources:** R2 (Claude) §2.

## Auth and pairing: loopback + `tailscale serve` + identity allow-list + pairing token

- **Design:**
  - `tamok-host` binds 127.0.0.1.
  - `tailscale serve --https=443 http://127.0.0.1:<port>` publishes it as
    `https://<mac>.<tailnet>.ts.net` with a real certificate, which also satisfies iOS ATS.
  - The host trusts `Tailscale-User-Login` (and later app-capability headers) only from loopback
    peers, and requires the configured login.
  - Each phone pairs once: `tamok-host pair` shows a QR code with a one-time secret, and the app
    stores a device token in the Keychain. Writes require the token; tokens are revocable.
  - Fallback without Serve: bind the tailnet IP and check each connection with
    `tailscale whois`, as the prototype does.
- **What it buys:** no passwords, no public listener, HTTPS without managing certificates, and
  defence in depth against other tailnet nodes.
- **What it costs:** users enable HTTPS certificates in their Tailscale admin once, and Serve is one
  more moving part.
- **Rejected:**
  - **Binding 0.0.0.0:** exposes the host on the LAN.
  - **Embedded tsnet/libtailscale:** Go-only on the host; on iOS it breaks after suspension
    (tailscale/tailscale#21353).
  - **A vendor relay by default:** violates the governing sentence.
- **Sources:** R2 (Claude) §5, R3 (Claude) §2.6; verification notes.

## Session adapters (phase 1): zmx/SupaCode, herdr, Claude Code, Codex

- **Rule:** agent-native signals first, terminal scraping last (non-negotiable 4). Every adapter
  has scrubbed real fixtures and a test that fails loudly when a field disappears.
- **Claude Code:**
  - Sources: `claude agents --json` (official read-only list: pid, sessionId, status,
    waitingFor), `~/.claude/sessions/<pid>.json`, the transcript JSONL, and command hooks to the
    host's user-private Unix socket (`PermissionRequest`, `Notification`, `Stop`, `StopFailure`,
    `PostToolUse`, `PermissionDenied`, `SessionStart/End`).
  - **Native approvals are documented** (R2 verification):
    - The `PermissionRequest` command hook holds the prompt until the phone answers.
    - The forwarder prints `{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"|"deny"}}}`.
    - Empty output, an error or a timeout means no decision, so the normal terminal prompt
      applies. Never set `onFailure: "block"`.
    - `AskUserQuestion` answers go as `updatedInput.answers`.
    - In the main session the terminal dialog shows at the same time, and the first answer wins
      (user reports in GitHub issues, not docs).
    - Tamok learns that the user answered on the Mac from `PostToolUse`/`PermissionDenied` or
      the status file.
  - To identify the terminal, the forwarder selects terminal environment variables such as
    `$ZMX_SESSION`/`$TMUX_PANE`, which ties the hook to the zmx session without guessing.
  - The hooks are added to `~/.claude/settings.json` with the installed executable and socket path, coexist with
    Njunis's and Orca's, and are removable with `tamok-host hooks uninstall`.
  - **Orca's blocking `PermissionRequest` hook (timeout 130 s) can delay Tamok**, because all hooks
    finish before the decisions are merged. Orca and other desktop workspaces remain read-only
    (2026-11-27), so Tamok must coexist with it.
    - Phase 1 has a coexistence test with a fake Orca-style hook.
    - The host detects other `PermissionRequest` hooks and warns in the app.
  - The messaging socket (`messagingSocketPath`) is the documented inbox for messages between
    Claude sessions. It is not a user-input path, so Tamok does not use it.
- **Codex:**
  - Sources: rollout files + `session_index.jsonl`, and hooks in `~/.codex/hooks.json`.
  - Codex supports only `command` hooks (no `http`), so Tamok installs a tiny forwarder
    (`tamok-host hook codex`) that checks the Unix socket peer before forwarding the event.
  - A `PermissionRequest` hook can allow or deny, and any deny wins.
  - Hooks that are not centrally managed must be approved by the user once in `/hooks`.
  - **In 0.169 the normal `codex` TUI runs on a shared local app-server daemon**
    (`daemon_auto_start`). Tamok can probably list, read and subscribe to live threads, including
    approval requests, over its Unix socket without owning the process. Untested: this is
    spiked in phase 1, with hooks + rollouts as the guaranteed path.
  - `codex queue` (`thread/queue/add`, experimental) is an input path that counts as a write.
- **zmx (SupaCode):**
  - `ls`, labels, `history --vt --screen` for screens, `send` for input (does not take size
    leadership). No resizing ever.
  - The host always calls **SupaCode's bundled zmx binary**, because the IPC ABI changed in
    v1.0 and the daemon and client must match. It shells out and never speaks the IPC.
  - `zmx tail` strips ANSI, so it is unusable for the terminal view.
- **herdr** (`herdrdev/herdr`, Apache-2.0, 0.9.5 = latest): socket API / CLI (`herdr api`),
  agent status events, `pane run`. It is installed on this Mac, which makes it the second
  source.
- **Every adapter passes one conformance suite** (`Tests/TamokHostTests/Conformance`, TAM-46): list,
  status through the Claude/Codex enrichers, screen capped at `WireLimits.maxScreenBytes`, send =
  bracketed paste + Enter, paste without Enter, every key of the keys sheet, and "not running → no
  sessions, no errors, no process left behind". Each adapter decodes its recorded calls into the bytes
  the pane reads, so the checks are tool-agnostic. Tests: `AdapterConformanceTests`.
- **Auto-detection** (`SourceDetector`, `SourceRegistration.probes()`): an adapter is registered only
  while its binary exists and its server or socket runs (a bare `connect` or a read-only list, never a
  command that can start a server), re-checked every 15 s; the active ones are logged by name. A tool
  that runs but refuses Tamok until the user changes a setting (kitty without remote control, cmux in its
  default access mode) is `SourceProbe.Status.needsSetup`: not registered, logged once, listed by
  `SourceDetector.needingSetup()` for onboarding, and never changed by Tamok. Tests:
  `SourceDetectionTests`.
- **Every terminal adapter is verified against the real tool** (TAM-51): conformance on recorded,
  scrubbed output, plus an opt-in integration test (`TAMOK_<TOOL>_IT=1`) that starts its own throwaway
  instance, runs a raw byte recorder in a pane (`stty raw`, bracketed paste on, `cat > file`) and checks
  every write byte for byte against `CanonicalKeys` (`RealTerminal.checkWrites`). Versions as of
  2026-11-28: tmux 3.8, Zellij 0.46.1, WezTerm 20240203-110809-5046fc22, kitty 0.51.1, cmux 0.65.2.
- **tmux** (TAM-46; verified against tmux 3.8 in TAM-51, `docs/versions/2026-11-28-tmux-cli.md`):
  every socket in `tmux-<uid>` that accepts a connection, `list-panes -a -F`, `capture-pane -p -e`,
  `load-buffer -` (stdin) + `paste-buffer -p -r -d`, and `send-keys`. The plain CLI rather than control
  mode: control mode would mean a long-lived attached client, while one short command per read or write
  leaves nothing behind.
- **Zellij** (`ZellijSource`, `docs/versions/2026-11-28-zellij-action.md`): `list-sessions -n`, then
  `--session <s> action list-panes -a -j`, `dump-screen --ansi`, `write-chars` and `send-keys` for keys.
  No command it runs can start a session. Zellij reports no pid, so panes are matched to the server's
  child processes by foreground command and cwd; a tie gets no agent status. Cost: Zellij takes paste
  text only as a command argument, which other processes can read, so Zellij sessions get no text
  sending or pasting (no `.sendText`) and a start with a brief is refused (`ZellijSourceTests`,
  `StartBriefTests`).
- **Start briefs** (`docs/versions/2026-12-03-start-brief-delivery.md`): the brief is never a process
  argument. The agent starts without it, and the host sends it through the source's private text input
  once the new session is idle at its prompt, at most once, within 30 seconds (`StartBriefTests`).
- **WezTerm** (`WezTermSource`, `docs/versions/2026-11-28-wezterm-cli.md`): `wezterm cli
  --no-auto-start` per GUI (`gui-sock-<pid>`) or mux (`sock`) socket; `list --format json`, tty → pid
  through `ps`, `get-text --escapes`, `send-text` (stdin) for text and `send-text --no-paste` for keys.
- **kitty** (`KittySource`, `docs/versions/2026-11-28-kitty-remote-control.md`): kitty's
  remote-control protocol spoken directly over the user's socket (`ESC P @kitty-cmd` JSON), not
  `kitten @`, whose stdin mode adds an empty bracketed paste and whose inline text is escape-processed.
  Sockets found from kitty's own open Unix sockets (`ps` + `lsof`), so no config is read. Opt-in only.
- **cmux** (`CmuxSource`, `docs/versions/2026-11-28-cmux-api.md`): the v2 NDJSON socket API
  (`system.tree`, `surface.read_text`, `terminal.paste` with `submit_key: none`, `surface.send_key`,
  `surface.send_text`). Usable only in Automation mode, which the user sets; detection reads
  `cmux socket-status --json` without connecting. Plain-text screens only (cmux has no styled capture).
- `UnixSocketClient` is the one-request-per-connection socket client kitty and cmux share;
  `TerminalSummary` builds every terminal adapter's row the same way. Onboarding copy for the two
  opt-in tools is `SourceSetupGuide` in `TamokProtocol`.
- **Hook-only sessions** (`PlainTerminalSource`, source id `terminal`): Claude/Codex in a terminal no
  adapter knows, found through `ps` (tty, no multiplexer above) and the agents' files. Read and approve
  only; writes fail with `SourceError.readOnly` and a message for the phone.
- `OpenCodeSource` reads active conversations from OpenCode 2's authenticated loopback service.
  It polls session metadata, messages and pending permissions/forms. Responses to permissions belong
  in OpenCode's terminal because its API allows request IDs to be reused. `OpenCodeSourceTests`
  covers session states, transcript order, write refusals and loopback restrictions.
  (verified against local OpenCode server API)
- **Later (phase 5):**
  - Rex (`rex events --json`, `capture`, `send`; Tailscale-based auth);
  - Claude OSC 7501 (probe-gated, bonus signal).
- **Sources:** R2 (Claude) §3; local check; R2 verification note.

## Starting and Resuming Agents (TAM-26, TAM-27)

The start sheet names the destination machine and offers a picker when several machines catalog the same
repo. Each choice binds that machine's `HostClient`, original worktrees and terminal/conversation options.
`StartDestinationTests` checks second-machine start and resume routing and discards stale option responses
after a machine switch. A single machine needs no picker.
`readStartOptions` lists terminals and up to 30 recent conversations for an existing catalog folder.
`startSession` and `resumeSession` require a tap; the reply is `startResult`, followed by the existing
`writeResult`. `StartSessionFixtureTests` pins these additive v1 frames.

`StartService` must pass starts through WriteGate, recheck pairing and append an audit attempt before
creating anything. It retains in-flight requests across connections so duplicate taps with the same
request id share one result (`StartServiceTests`). Audit entries contain the operation, byte count and
outcome, never the brief. If a start fails after creating a worktree, the host keeps the worktree and
returns its path; it must not delete user work to roll back a partial start.

Each `SessionSource` advertises its start targets and implements `start`; the default refuses with
`notSupported`, including hook-only terminals (`StartAdapterTests`). tmux, Zellij, WezTerm and kitty
receive argument arrays. Shell-only APIs receive a generated launcher path; private argument files
preserve literal quotes, control characters and trailing newlines, then are removed before exec
(`AgentLaunchTests`). Briefs have a 16 KB UTF-8 cap. No sandbox or approval bypass is added.

New worktrees require a new user-named branch. The generic path uses an existing external worktree's
parent, or a `<repo>-worktrees` sibling when none exists, and `git worktree add -b`. It suppresses git
hooks for this operation. The tab manager's native worktree operation keeps its configured location.
`StartWorktreeTests` checks that the existing checkout and main commit stay unchanged.

This adds no dependency, target or external service. The cost is maintaining CLI fixtures and a bounded
conversation-metadata reader. Model/effort pickers and composer polish remain later work.

## Push: host → APNs directly with Hardmax AS's token key

- **Design:**
  - `tamok-host` signs an ES256 JWT (refreshed at most every 20 min, valid ≤ 1 h) and posts over
    HTTP/2 to APNs.
  - New APNs keys are either Sandbox or Production, so the host stores the environment with each
    device token and picks the key and host to match: Xcode builds get sandbox tokens,
    TestFlight/App Store builds production. That means two keys; one key serves every app in
    the team.
  - Payloads are capped at 4 KB. Always send `apns-push-type`.
  - Pushes go out for *needs you* and *failed*; a *done* push (working → idle after ≥ 10 s of
    work, "Claude is done") is opt-in with `"pushDone": true` (`PushDoneAndPresenceTests`).
  - No push for a session the app shows in the foreground: the app reports it with
    `ClientFrame.viewing` (nil in the background) and the host skips it; the app's `willPresent`
    also shows nothing for it (TAM-20, `PushCoordinatorTests`).
  - The app's `aps-environment` comes from the build configuration (`Config/Tamok-Debug.entitlements`
    = development, `Tamok-Release.entitlements` = production), and it reports the matching
    `PushEnvironment` from `#if DEBUG`, not from a runtime guess.
  - The visible payload is a generic alert ("Claude needs you", host name) plus the opaque session
    reference (`PushReference`, SHA-256 prefix of the session id). No plaintext repo names, prompts or
    code.
  - **End-to-end encrypted preview (2026-11-28).** The
    real title ("Claude needs you · tamok") and body (the open permission prompt as "<tool>:
    <command>", else the first 180 characters of the agent's last assistant message) travel only
    sealed, so Apple sees ciphertext:
    - Each paired device gets a random 32-byte key from the host, over the authenticated TLS
      connection: `PairResponse.pushKey` for new pairings, `ServerFrame.pushKey` after every
      `registerPushToken` (devices paired before TAM-30 get one then). The host keeps the key in the Mac Keychain and its public ID in
      `devices.json` (`PushPreviewKeyStoreTests`).
    - The host seals `{title, body}` with ChaChaPoly (CryptoKit), a fresh nonce per message and
      `tamok-push-preview:v1:<key id>` as authenticated data, per device, into
      `tamok.preview = {"v": 1, "kid", "box"}` and sets `mutable-content: 1`; the generic alert stays
      as the fallback. Text is stripped of escape and control characters and capped by characters
      and bytes; the payload stays under 4 KB (`PushPreviewTests`, `PushPreviewPayloadTests`,
      `PushPreviewTextTests`; format pinned by `packages/protocol/Fixtures/push-preview-vector.v1.json`).
    - On the phone the key is in the Keychain (after first unlock, this device only) in the access
      group `<team>.com.hardmax.tamok.push`, shared by the app and the Notification Service Extension
      `com.hardmax.tamok.notifications` through `keychain-access-groups` (no App Group). The app's own
      group stays first, so the device token stays private to the app.
    - The extension decrypts and replaces title and body; any failure leaves the generic alert
      (`PushPreviewDecoderTests`, `NotificationServiceTests`).
    - `"pushPreview": false` in config.json (or Settings → Notifications on the phone, TAM-50) sends only the
      generic alert (`PushPreviewNotifierTests`).
    - Rejected: an App Group (not needed for one Keychain item); AES-GCM (equivalent; ChaChaPoly's
      nonce is generated by CryptoKit and needs no IV handling); deriving keys from the device token
      (the token is not secret from Apple).
  - Phase 4: Approve/Deny notification actions that require unlock.
  - Push is opt-in in the host config.
  - A push goes out when a session moves into *needs you* or *failed*, at most once per session per
    60 s, with `apns-collapse-id` = session id and a 1 h `apns-expiration`; tokens APNs rejects
    (410, 400 `BadDeviceToken`) are dropped (`PushNotifierTests`, `APNsClientTests`).
- **What it buys:** no relay and no third party except Apple, the only path that reliably
  reaches a locked phone.
- **What it costs:**
  - The key belongs to the team that owns the bundle ID, so direct push only works for hosts holding that key
    own builds. Every other host (TestFlight testers now, the App Store later) pushes through the
    opt-in Hardmax relay ("Push relay" below), or uses its own build under its
    own team.
- **Rejected:**
  - **ntfy/Pushover/third-party relays:** extra processors.
  - **Silent pushes or background sockets:** throttled or suspended by iOS.
  - **Web Push:** needs a PWA.
- **Sources:** R3 (Claude) §2.1, §2.7; R3/R5 verification note.

## Push relay: Cloudflare Workers + Durable Objects, deployed with Alchemy (TAM-147)

Hardmax AS operates an optional relay (approved 2026-12-03) for hosts that do not hold Hardmax's APNs
key. The contract is `docs/PUSH-RELAY.md`; the server code lives in the separate private repository
`hardmax-as/tamok-services` (`push-relay/`, proprietary; `tamok-host` and the app use only its HTTP API).

- **Design:**
  - The phone registers its APNs token and environment and gets a handle, an owner key and a send
    key. It gives the host only the handle and the send key, so the host never sees the token.
    One registration per phone and paired host.
  - The host posts a kind and an agent from fixed lists, the session reference and the sealed preview
    (TAM-30). The relay renders the visible alert itself, so its key can only send fixed strings plus
    ciphertext, and no host name passes through it.
  - Both keys are derived from one Worker secret (`REGISTRATION_KEY`) and the handle, so the relay
    stores no secret per registration. Requests are signed with HMAC-SHA256 over method, path, time,
    host id and body hash, valid for ±5 min (`test/signature-vector.v1.json`, computed with `openssl`;
    the Apache side carries an identical copy).
  - One provider token per APNs environment, signed by a single `ApnsTokenIssuer` object and cached
    for 50 min, because Apple wants one refresh per 20–60 min and every isolate signing its own would
    exceed that.
  - Observability and logs are off; the code logs nothing (`worker.test.ts` fails on any console call).
- **Storage: one SQLite-backed Durable Object per registration, in the EU jurisdiction.**
  - Strongly consistent per handle: an unregister, a revocation or an APNs "unregistered" takes effect
    for the next request everywhere.
  - The exact per-registration rate limit (burst 20, then one per 30 s) is a token bucket in the
    object's memory, with no write per push. Last-used is written at most hourly; the object's own
    alarm deletes it after 60 days without use, so no cron or table scan.
  - Per host install id and per client address (new registrations only), the Workers Rate Limiting
    binding adds approximate, per-location caps (namespace ids 3001–3002).
  - Rejected: **KV** (eventually consistent for up to 60 s, so a deleted registration could keep
    working; one write per key per second; a write per push for last-used); **D1** (would work, but
    needs a write per push or the approximate binding for the exact limit, migrations and a cron for
    expiry, and one primary region); one object per phone (does not let unpairing one Mac revoke only
    that Mac).
- **Deploy: Alchemy 0.94.0** (the latest stable; 2.x is a beta built on Effect 4), the same tool as
  Hardmax's other Cloudflare services. `tamok-services/push-relay/alchemy.run.ts` declares stages `preview`
  and `prod`, is a dry run unless `TAMOK_RELAY_LIVE=1`, and keeps state in Tamok's own
  `tamok-alchemy-state` Worker. Inputs come from the Keychain (`env.sh`, account `tamok`).
  `apps/site/alchemy.run.ts` uses the same pinned `alchemy` 0.94.0 and `tamok-alchemy-state` Worker
  with `Website` (`spa: false`, Cloudflare Workers Static Assets) and `RedirectRule` (`tamok.app/*`
  → `https://tamok.dev/$1`, dry run unless `TAMOK_SITE_LIVE=1`), superseding manual Cloudflare Pages
  Direct Uploads.
  Rejected: wrangler with a checked-in config (a second deploy tool, secrets put by hand).
- **Tests: `bun test`** against the plain modules with in-memory fakes for storage, the clock, the
  rate-limit binding and APNs. No dependency beyond Bun. Rejected: Vitest with
  `@cloudflare/vitest-pool-workers` (runs workerd and real Durable Object storage, at the cost of
  Vitest, Miniflare and the workerd binary); the first `preview` deploy covers what fakes cannot.
- **Dependencies (dev only; the Worker has none at runtime):** `alchemy` 0.94.0, `typescript` 7.0.2,
  `@cloudflare/workers-types` 5.20261201.1, `@types/bun` 1.4.5, `oxlint` 1.96.0, `oxfmt` 0.81.0, pinned
  exactly in `tamok-services/push-relay/package.json`.
- **Cost: expected $0–5 a month.** SQLite Durable Objects are on the Workers Free plan (100,000 requests,
  13,000 GB-s, 5 million rows read and 100,000 rows written a day, 5 GB). One push is one object request
  (plus one to the issuer when an isolate holds no fresh provider token) and one row read. On Workers Paid ($5/month minimum, 1 million object requests and
  400,000 GB-s a month included, then $0.15 per million requests) Tamok's volume stays inside the
  included amounts, so the relay adds nothing if the account already pays for Workers.
- **HTTP/2 to APNs from a Worker: verified on `preview` 2026-12-03.** APNs requires HTTP/2 and answers an
  HTTP/1.1 request in HTTP/2 framing, which a client sees as a protocol error, not as a status. `smoke.ts` with an
  all-zero device token got `410 gone` for both environments. The relay answers that only when APNs returned
  `BadDeviceToken`, `DeviceTokenNotForTopic` or 410, so the Worker's plain `fetch` completed an HTTP/2 exchange and
  APNs accepted the provider token, which it checks before the device token
  (`docs/versions/2026-12-03-cloudflare-push-relay.md`). No device received anything.
- **Host and app (code proves):** relay mode is opt-in per host and announced with `ServerFrame.pushRoute`
  before any session frame; the app sends its APNs token only to a host that did not announce it, so a relay host
  never sees it (`PushRelayOverTheWireTests`, `HostConnectionPushRouteTests`). The host sends each device by its own
  route (`PushRelayRoutingTests`); the app registers per Mac and cleans up on removal and on a switch back to direct
  (`PushRelayRegistrarTests`, `PushRelayAppModelTests`). Details: `docs/PUSH-RELAY.md`, "How tamok-host and the app
  use it".
- **Not done, proposed for later:** App Attest on registration, so only the genuine app can create
  registrations; today the per-address limit and the 60-day expiry bound junk registrations.
- **Sources:** `docs/versions/2026-12-03-cloudflare-push-relay.md`.

### Operational notifications and direct feedback relay (`tamok-services/notifications/`, TAM-148)

**Approved 13 December 2026.** One proprietary Cloudflare Worker (`tamok-notify-prod` at
`https://tamok-notify.hardmax.no`, managed via Alchemy 0.94.0 with zero runtime dependencies and
observability off) serving three operational flows into Hardmax AS's Slack workspace (`#tamok-users`
and `#tamok-feedback`):

- **Direct in-app feedback (`POST /v1/feedback`):** replaces `mailto:`-only fallback when Sentry DSN
  is not configured, giving macOS Workspace and iOS a working one-click **Send Feedback** button
  (`WorkspaceDirectFeedbackEndpoint`, `TamokDirectFeedbackEndpoint`). Guarded by a 16 KiB body cap,
  rate-limit namespaces `3003`–`3004`, strict allowlisted diagnostics, and zero-width Slack escaping.
  Open-source forks can override or set `TamokFeedbackURL = disabled`.
- **GitHub webhooks (`POST /v1/webhooks/github`):** HMAC-SHA256 verified repository events (`star`,
  `fork`, `release`, opened `issues` / `pull_request` / `discussion`).
- **Aggregate macOS download counter (`GET /v1/download/macos/latest`):** EU SQLite Durable Object
  (`DownloadMetrics`) storing only daily/total integer counts (no IP, cookie, or device IDs) before
  a `302` redirect to the signed DMG on `tamok-updates.hardmax.no`, plus a daily cron summary.
- **What it buys / costs:** $0 additional cost inside the existing Workers plan, zero third-party
  analytics SDKs, and clean separation between proprietary Hardmax operations (`hardmax-as/tamok-services`) and the
  Apache-2.0 clients (`apps/`).
- **Rejected alternatives:** shipping Slack webhook URLs in client binaries (would expose secrets);
  using third-party analytics SDKs (conflicts with zero-tracking promise).

## Terminal view (iOS): SwiftTerm, pinned exactly

**6 December 2026, TAM-188 experiment.** Use UIKit’s per-view update link to schedule complete live grids before SwiftTerm’s display callback in Debug builds. This keeps the pinned package and its renderer intact and lets us measure the cost of the extra scheduling step on a phone. The device comparison must cover echo latency, presented output cadence and idle energy before we consider a release change.

- **Design:**
  - The view is fed by the host's VT snapshot (`zmx history --vt --screen`) plus coalesced
    updates.
  - It renders at the host's column count with pinch-zoom and pan, and is read-only by default.
  - Input goes through the composer and the quick-key row, never by resizing the PTY.
  - A pull down at the top of Terminal reads one bounded window from a source advertising
    `readTerminalHistory`. The phone must keep that window still until **Return to live**.
    When a full-screen program retains only its visible rows, **Open chat history** opens the
    session transcript if available. (covered by `TerminalHistoryHostTests`)
- **What it buys:** a maintained MIT UIKit terminal with iOS input work done.
- **What it costs:** SwiftTerm is in a "preview before 2.0" series (v1.99.5, 2026-12-01, MIT)
  with API removals, so pin it exactly and expect a 2.0 migration.
  - **Upgrade 2026-12-05 (TAM-171):** 1.99.4 → 1.99.5 for the Mac Metal renderer's IME fixes. The
    build tool plugin, its generator and SwiftTerm's manifest are identical between the two tags, so
    the trust decision below carries over. The iOS view keeps the Core Graphics renderer. See
    `docs/versions/2026-12-05-swiftterm-1-99-5.md`.
  - **Decision (2026-11-27):** 1.99.4+ ships a SwiftPM
    build tool plugin (`SwiftTermBuildInfoPlugin`: generates build info from SwiftTerm's own git
    checkout and a terminfo table). It is trusted: `-skipPackagePluginValidation` in
    `scripts/test`, `scripts/release-testflight` and CI; "Trust & Enable" once in Xcode for GUI
    builds. Re-check the plugin on every SwiftTerm upgrade. See
    `docs/versions/2026-11-27-swiftterm-1-99-4.md`.
- **Untrusted output:** before SwiftTerm sees a screen, `VTSanitizer` (TamokClient) strips every
  OSC string (OSC 8 links, OSC 52 clipboard, titles), DCS/APC/PM/SOS strings, their 8-bit forms and
  the resize sequences (`CSI … t`, DECCOLM); the view takes no input and its delegate drops
  replies, link taps and clipboard requests. Tests: `VTSanitizerTests`.
- **Rejected:**
  - **libghostty-vt (for now):** MIT, stable C ABI, and signed versioned xcframeworks for macOS
    and iOS (1.0.0–1.0.2 on release.files.ghostty.org). There is no renderer, and its
    snapshot format is outside the ABI promise. A time-boxed spike decides whether Tamok draws the
    cells itself (Linear).
  - **xterm.js in a WKWebView:** a web view in a native app for the core screen.
  - **A custom renderer:** too much for v1.
- **Sources:** SwiftTerm package manifest and iOS simulator tests.

## Visual design (iOS): Fjellglass, Hanken Grotesk + JetBrains Mono (2026-11-28)

- **System "Fjellglass"** in two moods that follow the system theme: **Polarnatt** (dark: page `#0b1016`,
  ink `#eaf2f6`) and **Daggry** (light: page `#eef2f4`, ink `#13191e`), from the approved round-2 design
  reference. A green leading edge (`#59e3a7` / `#23946a`) means working, ember (`#f08a5d` / `#c4552d`) means
  needs you. Status *text* at dawn is a step darker than the edges so it meets AA. The terminal view and the
  empty state's ASCII panel stay dark in both moods. Replaces the 2026-11-27 paper palette.
- **How:** `apps/ios/Tamok/Design/`:
  - colour sets in `Palette.xcassets` (Any = Daggry, Dark = Polarnatt), `Palette`, `Fjellglass` (moods,
    scene clamp, washes, glass parameters, `GlassLens`);
  - `GlassSurface`: native Liquid Glass cards (`glassEffect(.regular, in:)`, iOS 26) with the card colour at
    86 % under the text and the status edge; a solid card with Reduce Transparency. Rows, the connection pill
    and the live card use it;
  - the **Today card** starts collapsed with agent time, answers and optional earnings. It remembers both
    its expansion and its selected page. The expanded card shows daily figures, plus an Earnings page when
    a machine reports earnings. After an hour of agent time, it may show a Njunis invitation once in seven
    days if every machine reports Njunis absent. Permanent dismissal is stored on the phone
    (`TodayCardTests`, `TodayCardSnapshotTests`, `TodayLimitsUITests`);
  - `TamokdalBackdrop` (the valley behind the inbox's large title, washed with the page colour, fading out
    above the rows) and the Today card's live **reeded glass** (`TodayGlassSurface`): a port of the
    reference's WebGL `GLASS_SCENE` + `GLASS_FS` to Metal, drawn by a small `MTKView` (`FjellglassView`). A
    finger on the card is a round Gaussian lens that parts the ribs and clears the frost, with no vertical
    seam (the phase shift is continuous across the lens axis). 30 fps (60 while touched), backdrop 20 fps at
    2×; still with Reduce Motion; a solid card with Reduce Transparency;
  - `Wordmark` (lowercase "tamok" with a blinking mono underscore in aurora green) on the pairing screen
    and as the inbox's title above the connection pill (the bar's own title removed; `.largeTitle` toolbar items did
    not render, docs/versions/2026-11-28-largetitle-toolbar-item.md; `TodayLimitsUITests`);
    `AsciiRange` + `AsciiRangeView` ("ASCII-tinder", "No agents running_"): distinct peaks of their own
    height and width up to 80 % of the panel, with continuous steep flanks (avoiding a low, flat silhouette
    ridged noise alone too low and flat; `AsciiRangeTests.peaksAreTallAndVaried`);
  - the app icon "Dal", drawn by `scripts/brand/make-icon.swift` as one opaque 1024 px PNG in a single-size
    `AppIcon.appiconset`; iOS derives dark and tinted (`docs/versions/2026-11-28-app-icon-single-size.md`).
- **Appearance setting (2026-11-28):** Settings → Appearance with System (the default), Light (Daggry)
  and Dark (Polarnatt), remembered per device (`@AppStorage("appearance")`) and applied with
  `.preferredColorScheme` at the root, so palette tokens, sheets and both glass scenes follow it
  (`AppAppearanceTests`, `AppearanceUITests`, which reads Debug-only `MoodProbe` elements). The Debug-only
  `-TamokAppearance` launch argument still pins a mood over it for screenshot tests.
- **Shaders are compiled at runtime** (`MTLDevice.makeLibrary(source:)`, source in
  `FjellglassShaderSource.swift`). A `.metal` file would need Xcode 27.2's separately downloaded Metal
  Toolchain on every Mac and on the CI and TestFlight runners
  (`docs/versions/2026-11-28-metal-toolchain-runtime-compile.md`). Cost: the first frame waits for one
  compile (cached by the system afterwards); shader typos fail at runtime, which `FjellglassMetalTests`
  catches.
- **Contrast:** the shaders clamp every channel of the scene to the mood's range (night ≤ 75 % grey, dawn
  ≥ 42 %), so text over the scene has a computable worst case. Tests: `PaletteContrastTests` (every text
  token on page, card and bubble; status edges ≥ 3:1; text on glass surfaces over the washed scene; the large
  title over the backdrop ≥ 3:1; Today card text on the scrim; the ASCII panel; both fonts registered);
  `FjellglassMetalTests` (the shaders compile, and rendered scene and glass pixels stay inside the range);
  `FjellglassTests` (rib width, lens radius, the seam-free lens, lens easing, Reduce Motion time, cursor
  blink, uniform layouts); `AsciiRangeTests` (golden drawing for the reference seed, structure);
  `FjellglassUITests` (gestures), `FjellglassMetalTests` (both shaders) and the light and dark reference images in `apps/ios/Snapshots`.
- **Fonts:** Hanken Grotesk for the human voice (variable `HankenGrotesk-Variable.ttf` from `google/fonts`,
  `Design/Fonts/OFL.txt`); **JetBrains Mono 2.304** for the agent voice: activity lines, commands, tool
  calls, the live card, PR badges and times (variable `JetBrainsMono-Variable.ttf` from the official
  JetBrains/JetBrainsMono GitHub release, `Design/Fonts/JetBrainsMono-OFL.txt`;
  `docs/versions/2026-11-28-jetbrains-mono-2-304.md`). Both registered with `UIAppFonts` in
  `apps/ios/Config/Tamok-Info.plist`. The SwiftTerm terminal keeps the system monospaced font, which its
  column fitting is measured against.
- **What it buys:** Tamok's own look (the valley, the aurora, the prompt in the icon) instead of stock iOS, a
  clear human/agent split in type, and status you can read from the edge of a row.
- **What it costs:** about 300 KB more font (JetBrains Mono) and the shader code; no runtime dependency, no
  network, no service. Both fonts are SIL OFL 1.1: bundling and redistribution allowed, not sold alone.
  Updating JetBrains Mono is a manual copy from a release. The glass draws on the GPU while the inbox is on
  screen (30 fps card, 20 fps backdrop); Reduce Motion stops it.
- **Rejected:** SwiftUI `layerEffect` with a `[[stitchable]]` `.metal` file (simplest, but needs the Metal
  Toolchain component in every build environment); a static image for the scene (no aurora, no lens);
  Schibsted Grotesk + IBM Plex Mono, Familjen Grotesk + Geist Mono and Martian Mono (the reference's other
  type pairs; chose Hanken + JetBrains); separate light and dark icon designs (one unified icon).

## Dictation through the iPhone keyboard (2026-12-02)

The composer uses the native multiline text field. iOS handles the keyboard microphone,
language selection and transcription. The user can edit the resulting text and send it
with the same controls as typed text. Tamok needs no microphone permission for this flow.

## Lint and format: SwiftFormat + SwiftLint, pinned

- **What it buys:** the oxfmt + oxlint pair from the gold stack. SwiftLint custom rules enforce
  the concurrency bans.
- **Wiring:**
  - Run in the pre-commit hook (check only, never fix) and in CI.
  - A Claude Code `PostToolUse` hook can lint touched Swift files automatically.
  - Versions are pinned exactly in `mise.toml`. mise is a new tool to install; it pins both
    linters, and the Homebrew formulae cannot be pinned. SwiftLint is not on the CI image.
  - `xcprojformatter` checks `Tamok.xcodeproj` in pre-commit and CI.
- **Rejected:** Apple's bundled `swift-format` alone. It needs no install, but has fewer rules
  and little precedent; it stays the fallback.
- **Sources:** SwiftFormat and SwiftLint configs in `.swiftformat` and `.swiftlint.yml`.

## Testing

- **Unit:** Swift Testing (`@Test`, `#expect`) everywhere; XCTest only for XCUITest.
- **Contract:** golden JSON fixtures in `TamokProtocol`, decoded and round-tripped by host and app
  tests; the `protocolVersion` handshake is tested.
- **Adapters:**
  - Scrubbed real fixtures (session JSON, transcript JSONL, rollout files, zmx screen captures,
    hook payloads) in `packages/host/Tests/Fixtures/`.
  - A scrubber script removes paths, names and content.
- **Snapshot:** swift-snapshot-testing for the list row, approval card, diff viewer and terminal
  view, on a pinned simulator device and OS.
  - Wired in TAM-54: 1.19.7 pinned exactly as a package of the Xcode project, linked to `TamokTests` only
    (docs/versions/2026-11-28-swift-snapshot-testing-1-19-7.md). `TamokSnapshot.assert` renders a view at a fixed
    size and 2× scale in light or dark and a Dynamic Type size; references live in `apps/ios/Snapshots/<test file>/`,
    outside the synchronized test folder. Covered so far: the diff viewer (`DiffSnapshotTests`, 2 appearances ×
    3 sizes) and the Today card per mood (`TodayCardSnapshotTests`; the Metal glass is not in the image).
  - Re-record after a deliberate visual change with `TAMOK_RECORD_SNAPSHOTS=1 scripts/test` (or only the
    snapshot suites with `TEST_RUNNER_SNAPSHOT_TESTING_RECORD=all xcodebuild test … -only-testing:TamokTests/
    DiffSnapshotTests`), look at every changed PNG, then commit them. `TEST_RUNNER_SNAPSHOT_TESTING_RECORD=failed`
    re-records only the references that no longer match.
  - The pixel gate is the local run on the pinned Simulator. Hosted CI renders every snapshot too, but its virtual
    GPU and OS build differ from the reference Mac, so it runs with `TAMOK_PIXEL_SNAPSHOTS=advisory` and reports a
    mismatch as a known issue instead of a failure (`TamokSnapshot.pixelComparisonIsAdvisory`).
- **E2E:**
  - XCUITest (`FixtureHostE2EUITests`) drives the app against a real `tamok-host serve --fixtures`
    process: scripted in-process fake agents (`FixtureSource`) behind the real server, protocol and
    audit log. `scripts/e2e` starts it on a free loopback port with a throwaway data directory.
  - Fixture mode alone has a reusable pairing code (`TAMOK_FIXTURE_PAIRING_CODE` or printed at start)
    and `/fixtures/*` controls (state, reset, set a session's state, restart), all behind that code;
    a host without `--fixtures` has neither (`FixtureModeTests`).
  - Screenshots are attached to the test result and exported as CI artifacts.
  - The Simulator shares the Mac's loopback, so no tailnet is needed in CI.
  - Push is tested with `xcrun simctl push` and the host's real payload.
- **Benchmarks (TAM-158, proposed 2026-12-04):** `apps/macos/Benchmarks/` compares terminal apps
  from outside the process: launch, idle cost, key-to-glyph latency, tab switches and output under
  load. It buys a repeatable side-by-side table for each release. It costs no dependency, package
  target or CI time: `bench` compiles its Swift and C sources with the installed toolchain, and the
  owner runs it in a quiet window. [Harness](../apps/macos/Benchmarks/README.md)
- **Rejected:**
  - **Maestro as the gate:** it lagged Xcode 27 by six weeks. The installed 2.11.0 cannot boot
    Xcode 27 simulators (≥ 2.12.1 is needed). It stays optional for exploratory flows.
  - **PactSwift:** golden fixtures suffice with one producer and one consumer.
- **Sources:** Swift Testing and `swift-snapshot-testing` docs.

## CI and releases

- GitHub Actions (`.github/workflows/ci.yml`) runs website checks (`ubuntu-latest`) and Swift lint and package
  tests (`xcode-27`) on pull requests and pushes to `main`. Non-draft pull requests also run the iOS unit tests.
  Three shards each of UI tests and fixture E2E (`scripts/ios-shard`) run nightly on `main` and on manual runs: on
  the hosted VMs they take about an hour (an 18-minute build plus 30–60 s per UI test), so they report instead of
  blocking pull requests, and the local `scripts/test` and `scripts/e2e` runs stay the gate for UI changes.
  - The Simulator is booted fully before `xcodebuild` starts (`scripts/sim-boot`): hosted VMs missed xcodebuild's
    120-second launch window when it cold-booted the device itself.
  - A change that touches only documentation or the website skips the host and iOS jobs (`scripts/ci-changes`);
    the site check and lint still run.
- `.github/workflows/m1-benchmark.yml` is a manual workflow that runs the headless multiplexer suite
  (`prototypes/keeper-m0/backends.sh`) on GitHub's Apple-silicon runner (`macos-26`).
- Official App Store, TestFlight, and notarized macOS Sparkle releases are signed and uploaded by
  Hardmax AS maintainers.

## Crash reporting: Sentry (opt-in) + Apple Organizer/MetricKit

- **Design:**
  - The iOS app and Mac Workspace use `sentry-cocoa` (`9.36.1`, pinned 2026-12-09 for its Swift 6.4
    `MetricKit` fix and static `Sentry.xcframework` product; see `docs/versions/2026-12-09-sentry-cocoa-9.36.1.md`),
    with the DSN injected at build time from a CI secret (`SENTRY_DSN_IOS`, `SENTRY_DSN_MAC`).
  - `tamok-host` uses a zero-dependency pure-Swift Sentry v7 envelope HTTPS reporter
    (`packages/host/Sources/TamokHost/CrashReporting/`) so `packages/host` stays cross-platform
    (macOS + Linux) without linking Apple UI/ObjC frameworks.
  - Builds without a DSN (forks, self-builders, simulators, `--fixtures`, tests) never initialize
    Sentry and send nothing. Reporting is opt-in everywhere (consent under GDPR Art. 6(1)(a) and ekomloven
    § 3-15, decided 2026-12-16): off on a fresh install until the user turns on Settings → Crash reports
    (`crashReportingEnabled`) or sets `"crashReportingEnabled": true` in `tamok-host`'s `config.json`
    (`CrashReportingTests`, `WorkspaceCrashReportingTests`, `HostCrashReportingTests`).
  - No session data: crashes and fatal errors only, with `sendDefaultPii = false`, `enableLogs = false`,
    `enableMetrics = false`, tracing/profiling/replay/swizzling disabled, and `maxBreadcrumbs = 20`.
    A unit-tested `beforeSend` and `beforeBreadcrumb` scrubber strips `user`, `request`, `extra`,
    `serverName`, `device_app_hash`, sensitive keys, filesystem paths, URLs/`*.ts.net`, IPs, and tokens
    (non-negotiable 3), and no screenshots or view hierarchy are attached.
  - Apple's Organizer and MetricKit run alongside it.
- **What it buys:** opt-in crash and error reports from devices and hosts that enable crash reporting during
  build-out, as in his other projects.
- **What it costs:**
  - Sentry is a third-party processor, which adds an App Privacy disclosure ("Crash data",
    "Diagnostics").
  - It is one more SDK in an app that can type into terminals.
  - Crash reporting stays strictly opt-in (off by default) and requires a build-time DSN.
- **Rejected:** Apple only (fewer details, delayed, nothing from the host).
- **Sources:** Sentry Cocoa SDK docs and unit-tested scrubber rules.

## Licence: Apache-2.0, with a TRADEMARK.md and DCO sign-off (2026-11-27)

- **Why:**
  - It is permissive with an explicit patent grant.
  - It is the licence of Swift itself and of herdr.
  - It is App Store compatible.
  - It matches a personal, non-commercial project.
  - A separate trademark policy stops forks from using the name and icon.
- **Alternative:** **MPL-2.0** if modified files must stay open (file-level copyleft,
  App Store compatible as VLC for iOS shows); Claude R5 recommends it.
- **Rejected:**
  - **GPL/AGPL:** App Store conflict once outside contributors hold copyright (the VLC history);
    would force a CLA.
  - **FSL:** not open source.
  - **MIT:** fine, but no patent grant.
- **Sources:** R5 (Claude) §6; R3/R5 verification note.

## Name: Tamok (approved 2026-11-27)

**Decision 2026-11-27:** **Tamok** (from *Tamokdalen* in Troms, Norway) is the product name, repository (`hardmax-as/tamok`), bundle ID (`com.hardmax.tamok`), and App Store listing.

- **Clearance notes (2026-11-27):**
  - No conflicting App Store app, npm package, Homebrew formula, or trademark hit found in initial searches.
  - Two syllables, easy to pronounce outside Norway. Domains `tamok.dev` and `tamok.app` registered on Cloudflare Registrar (2026-12-10).

## Integration: Njunis earnings, optional and read-only

- **Decision 2026-11-27:** The Today card's Earnings page is a **voluntary integration** with Njunis: off by default, turned on with
  `tamok-host integrations njunis enable` or `"njunis": {"enabled": true}` in config.json
  (asserted in `packages/host/Tests/TamokHostTests/NjunisSettingsTests.swift`).
- **How:** `EarningsSource` checks the local daemon's public `/healthz` before reading `/status`,
  `/roi` and `/report/summary` with its bearer token. The phone receives totals, measured hours and
  client and repo display names. An unsupported API version replaces the figures on the Earnings page
  (`EarningsSourceTests`, `GoldenFixtureTests.earningsFramesMatchGoldenFile`).
- **Paths:** data home `~/.njunis` (fallback `~/.ait`), `NJUNIS_*` env before `AIT_*`; API contract v1
  (docs/versions/2026-11-28-njunis-api-v1.md).
- **Rejected:** reading njunis's SQLite directly (bypasses its auth and schema); computing earnings in
  Tamok (duplicates njunis's billing rules); turning it on automatically when the token file exists
  (opt-in only).

## Today Stats (TAM-49, TAM-64)

Agent-hours sum the working intervals of individual sessions. Active measures the time when at least one
session worked. Two agents working together for an hour contribute two agent-hours and one active hour.
Both figures start at the host's local midnight. Waiting episodes and answer times come from observed
status transitions. A session answers a wait when it resumes work or goes idle (`TodayLedgerTests`).

The host merges local turn records with live intervals in `today.json` (0600, hashed session IDs).
On restart it closes open work at the last save and reads today's records again. A late installation
can recover completed sessions. The card marks Agent-hours “at least” when the host hits a backfill limit.
The Today details show the longest sessions, repo totals, each machine
and recorded waits. The other two pages show usage windows and earnings breakdowns on the back.
The pager saves a dot selection or a settled swipe and restores the chosen page when its host data
arrives after launch (`TodayLimitsUITests.testSwipeSelectionAndRestorationFollowTheVisiblePage`, `InboxUITests.testEarningsCardTicksAboveTheInbox`).
See `TodayBackfillTests`, `TodayLimitsUITests` and
turn boundaries and read limits.

## Usage limits: native in Tamok, read-only, never the statusLine (2026-11-28)

- **Decision:** Claude Code and Codex usage limits are a free Tamok feature that works with local files alone: percent used per window (weekly, 5 h, per model), plan type, time to reset, and push at
  80 % and 95 % of a window and when a capped window resets.
- **Sources, verified against local agent files and fixtures:**
  - Codex: rollout `token_count` events carry `rate_limits` (`primary`/`secondary` with
    `used_percent`, `window_minutes`, `resets_at`, plus `plan_type`); seen 2026-11-28 in
    `~/.codex/sessions/…/rollout-*.jsonl` (docs/versions/2026-11-28-codex-rate-limits.md).
  - Claude Code: `~/.claude.json` → `cachedUsageUtilization.utilization.limits[]`, written by Claude
    Code when the user opens `/usage`; used only when < 1 h old and `resets_at` is in the future
    (docs/versions/2026-11-28-claude-usage-cache.md). An expired or missing value is unknown.
  - With Njunis enabled and API v1 available, each usage poll reads seven days of `GET /plan-usage`
    with a 20-second timeout. For matching windows the newest usable observation wins. A Claude
    measurement less than one hour old may have an unknown reset. An older measurement requires a
    future reset. The host sends it in the optional `lastKnownPercent` field and the phone shows
    its age. At reset the percentage expires. Codex keeps its
    one-day lookup and one-hour freshness limits for daemon readings. Failed requests fall back to
    the local files. Threshold alerts require a current reading (`PlanUsageTests`, `UsageLimitAlertTests`).
- **Never take over Claude Code's `statusLine`.** There is one, and Njunis uses it for capture; Tamok
  reads without touching the user's config (non-negotiable 2).
- **Rejected:** requiring Njunis for limits; a statusLine wrapper
  (breaks Njunis and the user's own line); estimating Claude limits from token counts (a guess).
- **Implemented (TAM-45, 2026-11-28):** `UsageLimitsReader` reads both sources every minute, read-only:
  Codex from a 256 KB tail of the newest rollouts in the day folders of the last 8 days; Claude from
  `~/.claude.json` (or `$CLAUDE_CONFIG_DIR/.claude.json` when the user set it; Tamok never sets it), only
  `limits[]`, with both gates. A window whose `resets_at` has passed is unknown for both agents
  (`UsageLimitParserTests`, `UsageLimitsSourceTests`, fixtures scrubbed from real files). The optional
  `usageLimits` frame feeds a pinned inbox strip. Each provider shows its highest current utilization
  and reset time. A tap opens all windows with their models or plans and reset dates
  (`LimitsFormatTests`, `TodayLimitsUITests`).
- **Limit pushes are opt-in** (`"pushLimits": true` or `TAMOK_PUSH_LIMITS=1`, with push on): 80 % and 95 %
  of a window once per window period, and a reset push when a window that reached 95 % resets; the first
  reading after start is a baseline; at most 4 limit pushes an hour (`UsageLimitAlertTests`). The visible
  alert is "Codex weekly limit at 80 %" / "on <host>" (agent from the fixed set, window length, threshold;
  no session data); the model name and time to reset travel only in the sealed preview
  (`UsageLimitsSourceTests.theNotifierPushesAGenericVisibleAlertWithTheDetailSealed`).

- **Several machines (TAM-55):** limits belong to an account, not a machine, so the inbox merges every
  machine's `usageLimits` with one rule (`UsageLimitsMerge`): matching pools and durations with compatible plans (including missing plans) whose
  resets lie within 5 minutes of each other (or where one is unknown) are one window. Historical Claude
  observations require two matching open resets. The reading captured
  last wins (a known percentage beats an unknown one); windows that reset at clearly different times are
  different accounts and both stay (the second gets id `<id>#2`); a reading whose reset has passed is dropped
  when a later one exists. No host says which account it uses, so two accounts on the same plan that reset
  within 5 minutes of each other would show as one (`UsageLimitsMergeTests`).
- **Workspace status bar between probes (0.3.5):** Workspace keeps the last reading of each window that has a
  value and an open period in its own UserDefaults (`workspace.usage.lastKnown.v1`, at most 32 windows and
  64 KB, written after a refresh only when the saved readings changed, no extra polling). Codex and Gemini
  readings older than a day are not kept, as for daemon readings. At launch Workspace shows the saved readings
  as "Last 42%" while the first probe runs. Later, a fresh window without a value takes the earlier value of the
  same window id and period, and an agent with nothing fresh keeps its earlier windows, always marked "Last"; a
  fresh value or reset wins, so an account switch or an early reset never brings an old value back. Until the
  launch's first probe has answered, a window without any value reads "…"; afterwards it reads "Unknown"
  (`LocalUsageLastKnownTests`). No account identifies itself, so the readings are kept per window id.

## Several machines in one app (TAM-55, 2026-11-28)

- **Decision:** the app pairs any number of machines, one `tamok-host` each, and shows them in one inbox
  (docs/BRIEF.md "Positioning"). No new dependency, service or target.
- **Stored per machine:** a `HostRecord` (id, address, device id, token, the host's name, an optional name on
  this phone, the push preview key's id, when it was paired) as one Keychain item per machine
  (`KeychainHostRecordStore`, service `com.hardmax.tamok.hosts`, after first unlock, this device only). The key
  bytes stay in the shared push-key group the Notification Service Extension reads, looked up by the key id in
  the push (`MultiHostPushTests.theExtensionPicksTheKeyWhoseIdMatches`).
- **Upgrade:** the single pairing from before (`com.hardmax.tamok.host`/`default`) becomes the first record at
  launch, with its pins moved under the new id; the old item is deleted only once the record is saved
  (`HostRecordTests`, `MultiHostAppModelTests.anUpgradeKeepsTheSinglePairingAndItsPins`).
- **One connection per machine:** each `HostLink` has its own `HostStore` and `HostConnection`, so reconnect and
  backoff are independent; foreground and pull to refresh reconnect all of them side by side.
- **Session ids are namespaced in the app** as `<hostId>/<sessionId>` (`HostSessionKey`): navigation, pins and
  push routing use the key, the host only ever sees its own id. Rows keep `session-<id>` identifiers and carry a
  text badge with the machine's name while more than one machine is paired.
- **Folders** merge a repo across machines only where the path and the name match; otherwise each machine keeps
  its own group, titled "name · machine" when titles would repeat (`InboxMergeTests`). A fourth view, "Hosts",
  groups by machine, then by multiplexer session read from the session id (`MachineLayout`).
- **Today card:** agent-hours, sessions and waits add up across machines. Active merges their working intervals; the median answer is the median of the
  machines' medians weighted by waits; a tap shows each machine (`TodayAcrossMachinesTests`). Earnings come from
  the first machine that sends them.
- **Push:** every machine registers the same APNs token. A tapped push's reference is resolved against every
  machine's sessions; when two machines know the same reference, the machine whose preview key sealed the push
  wins, then the push's host name, then pairing order (`PushRouting.sessionKey`). Only the machine that owns the
  session on screen is told it is on screen.
- **Pairing an address that is already paired replaces that machine's pairing** (same id, so its pins and name
  stay). Remove asks the machine to revoke this phone when it answers (at most 4 s), then forgets the record and
  its preview key.
- **Rejected:** one shared `HostStore` fed by several connections (sequence numbers and snapshots are per host,
  and a replay from one host would clear another's sessions); hashing host and session into one opaque id (pins
  and push routing need both parts back).

## Settings and onboarding from the phone (2026-11-28)

- **Goal:** every choice that used to mean editing `config.json` on the Mac is made from the phone.
- **Protocol** (`packages/protocol/Sources/TamokProtocol/HostSettings.swift`, golden fixtures
  `client-settings.v1.json`, `server-settings.v1.json`, `server-hook-plan.v1.json`; `HostSettingsFixtureTests`):
  `readSettings`, `updateSettings`, `planHooks`, `applyHooks`, `restartHost` and `revokeDevice`, each answered
  with exactly one `writeResult` and, before it, `settings` or `hookPlan`. Added in v1 without a version bump.
- **Allow-list:** the phone may write only `pushEnabled`, `pushDone`, `pushPreview`, `pushLimits`, `njunis.enabled`
  and `hostName` (1–64 characters, no control characters). An unknown key or a wrong type refuses the whole change
  and nothing is written; every other key in `config.json` stays as the user wrote it
  (`HostSettingsTests.onlyAllowListedKeysOfTheRightTypeAreAccepted`,
  `.writingKeepsEveryOtherKeyAndTrimsTheHostName`, `.anUnknownKeyIsRefusedAuditedAndNothingIsWritten`).
- **Live or after a restart:** the host name, done, preview and usage-limit pushes apply at once, and so does
  turning push off (or on again) while the run loaded its APNs keys; push turned on in a run without them and
  Njunis need a restart, which the settings say in `restartPending`
  (`HostSettingsTests.aSettingsWriteIsAuditedAndAppliedLive`, `.turningPushOnWithoutAnAPNsClientWaitsForARestart`,
  `.pushSettingsReachARunningNotifierWithoutARestart`). The usage-limit notifier is therefore built whenever push
  is on and sends only while `pushLimits` is on.
- **Restart:** only of tamok-host's own service, and only when something starts it again: launchd's KeepAlive
  (the host checks `XPC_SERVICE_NAME`, docs/versions/2026-11-28-launchd-xpc-service-name.md) or `scripts/e2e`
  in fixture mode. It never touches an agent (`HostSettingsHookTests.restartRunsOnlyTheHostsOwnRestartAndIsAudited`,
  `.restartIsRefusedWhenNothingWouldStartTheHostAgain`).
- **Hooks from the phone:** `planHooks` is a dry run (files, created or changed, events added or removed, the
  backup path) that writes nothing; `applyHooks` applies only that plan's id, once, within 5 minutes, and is
  refused when a file's bytes changed since. Same editor, backups and atomic writes as `tamok-host hooks`
  (`HostSettingsHookTests.aHookDryRunWritesNothingAndOnlyItsPlanIsApplied`,
  `.aPlanIsRefusedWhenTheFileChangedAfterTheDryRun`, `.uninstallRemovesOnlyTamoksHooksAndIsAudited`). Fixture mode
  and tests use a throwaway home, never the real `~/.claude` or `~/.codex`.
- **Audit:** every settings write is in `audit.jsonl` with a `detail` (keys and booleans, never the host name;
  the hooks' agents; the revoked device id). Reads and dry runs are not audited.
- **Detected tools:** Claude Code and Codex hooks (installed, out of date, missing, agent not found), every
  session source that runs, is installed (`SourceProbe.name`, `isInstalled`, `hint`) or needs a setting first
  (TAM-51's `SourceProbe.Status.needsSetup` reason, for kitty's remote control and cmux's mode; shown as the
  opt-in hint, `HostSettingsHookTests.terminalToolsListRunningAndInstalledSourcesOnly`), and whether the Njunis
  daemon answers on its port (no token read).
- **Pairing by QR code:** `tamok-host pair` prints a `tamok://pair?host=…&code=…` QR code drawn with CoreImage;
  the app scans it with VisionKit's `DataScannerViewController` (both system frameworks, no dependency;
  docs/versions/2026-11-28-visionkit-data-scanner.md; `PairingQRTests`). The camera string says it is used only
  for the pairing code.
- **App:** a six-step onboarding on first launch while nothing is paired (welcome, install with "waiting for your
  Mac…" against `/v1/health`, pair, notifications, your tools, the Today card's page), the demo one tap from the
  first page; Settings mirrors it and adds paired devices with revoke, the host name and "Pair another Mac"
  (`OnboardingTests`, `HostSettingsClientTests`, `OnboardingUITests`, `FixtureHostOnboardingE2EUITests`).
- **Rejected:** a generic "set any key" API (one typo away from changing the identity allow-list or APNs keys);
  restarting through `launchctl kickstart` from the host (needs the label and a shell; exiting under KeepAlive is
  simpler); installing hooks in one tap (the user must see which files change first); a Homebrew formula in this
  change (the install step shows the current path honestly).

## Optional Njunis integration & hosted services

- **Njunis integration:** Tamok and [Njunis](https://njunis.app) (also by Hardmax AS) are separate
  products that do not depend on each other. When the user enables the optional Njunis daemon,
  Tamok reads its versioned local HTTP API (`/status`, `/roi`, `/plan-usage`, `/report/summary`).
- **Licence and optional hosted services:** Everything that runs on the user's machines (`tamok-host`,
  `rosta`, Tamok Workspace, and Tamok for iPhone) is licensed under **Apache-2.0** with DCO 1.1
  sign-off and [`TRADEMARK.md`](../TRADEMARK.md). Hardmax AS may offer optional hosted services
  (such as the opt-in push relay); they are closed source and never required (see `README.md`).

## Terminal engine: libghostty-vt as a candidate (verified 2026-11-27)

libghostty-vt 1.0.x is MIT with a stable C ABI and official signed xcframeworks for macOS and iOS.
It would serve both the iPhone terminal view and the future Mac app, with Tamok drawing the cells.
SwiftTerm stays until a time-boxed spike shows libghostty-vt rendering a zmx VT snapshot on iOS.

## Mac client architecture (proposed, TAM-67)

- A native macOS app target and a separate per-user `tamok-host` keep the phone connected when the
  Mac window quits. They require authenticated local IPC and compatible releases.
- Start interactive tabs on zmx and keep tmux and herdr available through host adapters. Qualify
  the proposed keeper alongside them.
- Compare libghostty-vt plus a Metal grid with SwiftTerm on Mac in M0, one day immediately after
  phase 3. The former buys access to render state and costs us text shaping, selection and accessibility work.
- Extract a shared Fjellglass package when the Mac target needs the iPhone tokens. It buys visual
  consistency and requires platform-specific view implementations.
- Prefer a notarized Developer ID download for the full client. Sparkle 2 delivers signed
  updates through the approved Hardmax feed. Hardmax AS manages the signing key and release hosting.

See [`apps/macos/README.md`](../apps/macos/README.md) and [`docs/ARCHITECTURE.md`](ARCHITECTURE.md).

## Tamok terminal store (proposed, TAM-68, 2026-11-28)

Start on zmx. In parallel, qualify one minimal keeper per new Tamok session behind
`TamokPTYSource`. Owning the PTY master buys access to the original bytes for OSC 7501 and live
screen updates, exact input and explicit size control without a bundled third-party multiplexer.
It costs a process and libghostty-vt state per session, a versioned local socket protocol, and
responsibility for terminal replies, scrollback limits, recovery and upgrades.

**Hybrid target (TAM-69, decided 2026-11-28).** Keep the Mac and iPhone apps in Swift/SwiftUI
and the host in Swift for Apple frameworks and shared protocol types. Zig is the leading keeper
candidate for native libghostty-vt, fixed memory and future Linux support. M0 must build Swift
and Zig keepers and compare both with zmx on per-session physical footprint, key-to-echo p95/p99,
snapshot correctness on reattach and second-viewer behavior. Apply the
See [`prototypes/keeper-m0/README.md`](../prototypes/keeper-m0/README.md).

The host and keeper communicate across a local socket. One versioned schema defines the
length-prefixed binary frames. Generate both bindings, or check a hand-written Zig codec
against the shared golden fixtures used by Swift. Budget for schema and codegen maintenance,
two CI toolchains, less agent fluency in Zig and upgrades to the pinned pre-1.0 compiler.
See [`prototypes/keeper-m0/README.md`](../prototypes/keeper-m0/README.md).

Four keeper test targets use the pinned compiler’s native fuzzer. Two generate valid socket requests and terminal status reports. Two send arbitrary streams into the frame path and the status parsers, and `keeper.zig` exports `main` only outside test builds so they can import it. A separate test object for the C reader costs one compile step and keeps incompatible coverage metadata out of the Darwin fuzz runtime. [Compiler qualification and nightly command]

For experimental managed shells, the Zig keeper uses Apple's Security and CoreFoundation frameworks
to check the signing identity of the local peer when it requests control. Each grant incurs a
local signature check. (covered by `KeeperSigningTests`)

The keeper loads both frameworks at the first check instead of linking them (TAM-145). Linked, they
added about 0.5 MiB to every keeper, and successful checks added 0.9 to 1.7 MiB more. A grant is
checked in the keeper. The capability line of a status watch is advice, so a short-lived copy of the
keeper executable checks it, and a keeper that is only watched stays near 1.5 MiB. The cost is a
process start per watch handshake, about 10 ms, and a first grant that loads the frameworks, about
10 ms once per keeper. Running grant checks in the child as well was rejected: macOS cannot start a
program from an open descriptor, so a same-user process could replace the executable and answer its
own check. (covered by keeper memory tests)

The keeper packs idle blocks of its history ring with LZFSE from Apple's libcompression, which it
loads when a session first has a block to pack (TAM-145). Terminal text packs about 3 to 1 after
rounding to whole pages, so a full 64 MiB ring of text holds about 23 MiB of memory. The cost is one
more system library and 1.5 MiB of reserved address space in sessions that pack, and one to two
milliseconds of packing per 262,144 bytes of rendered history, spent a quarter of a block at a
time while the session is quiet. Rows, cursors and the budget are unchanged. Rejected: LZ4 from the same library
(about 2 to 1), zlib (the same ratio at half the speed), Brotli (it allocates on its own), the
compiler's own deflate (about 224 KiB of state for the same ratio as zlib), a hand-written LZ4 (more
code for the lower ratio), and `mmap(MAP_FIXED)` to return pages (a failed call can leave a hole in
the ring).
(covered by `history_ring.zig` tests)

The keeper gives the terminal's blank pages back to the system when a session rests (TAM-145).
libghostty-vt 1.0.2 zeroes a grid page it will use again and keeps it resident, which holds 370 to
720 KiB of zero bytes in every session that has printed 800 rows. One to two seconds after the
last event, the keeper overwrites the resident all-zero pages of that memory, where three or more
lie together, with a copy of untouched memory. The terminal reads the same, and an idle session
that has printed 900 rows or more falls from about 2.3 to about 1.7 MiB. A visit is 9 to 11 steps
of at most 8 region queries and 16 pages each, and the event loop looks for input between them, so
a key waits for at most about 0.3 million instructions. The cost is one to two million
instructions per burst of activity, a dependence on the VM tag the library gives its pages, and a
page fault when a page is next used. Rejected: the library's own compression (it finds no page to compress under the
keeper's scrollback limits), raising those limits so that it does (history capture and reflow
depend on them), `mmap(MAP_FIXED)` over the pages (a failed call may leave them unmapped),
`MADV_FREE_REUSABLE` (the library never announces reuse, so pages in use would be
missing from the footprint) and building a second terminal from a snapshot at rest (the copy
would have to reproduce every mode the library keeps).
(covered by `blank_pages_check.c`)

Reject tmux control mode as the sole backend because it would require tmux for new tabs and
does not answer Claude’s status probe. Reject zmx alone because its tested capture paths discard
OSC 7501. Both remain supported adapters. K1 is opt-in in Mac M2. K2 measurements and the K3
five-working-day trial govern the default for new Tamok starts. Keeper specification and gates

## Status signals: tamok-host parses OSC 7501 itself (verified 2026-11-27)

Claude Code ≥ 2.1.295 (here 2.1.332), Codex ≥ 0.163.0 (here 0.169.0) and OpenCode 2.x emit OSC 7501.
The tested zmx capture paths discard reports. tmux exposes them through control mode. The host
parses reports from adapters that supply the bytes and combines them with hook events. The legal
review of the status and resume specifications remains in TAM-36.

**Built in TAM-37 (2026-11-28; docs/versions/2026-11-28-osc7501-program-status.md).**
- The parser is Tamok's own, written from the spec's prose (`ProgramStatusReport`, `OSC7501Scanner`,
  `ProgramStatusRecords`): every limit is a hard cap, a sequence split across reads is joined, an OSC
  over 4096 bytes is skipped without being buffered, decoded text with a control character is refused,
  and invisible formatting is stripped before display.
- **Where the bytes come from, verified:** zmx 0.8.1 drops OSC 7501 from `history --vt` and `tail`, so
  zmx sessions get none. tmux drops it from `capture-pane -e` but passes raw pane output to control-mode
  clients, so `TmuxSource` runs one `tmux -C attach-session -t =<session> -f ignore-size` per tmux
  session that has an agent pane (`TmuxControlFollower`). It never sends a command, `ignore-size` keeps
  it out of window sizing, and it shows as an attached client in `tmux ls`; that visible client is the
  cost. Other adapters (Zellij, WezTerm, kitty, cmux, herdr) expose no raw stream to Tamok today.
- **Who reports:** Codex and OpenCode report without an answered probe, so their tmux panes now have
  program status. Claude Code reports only when the terminal answers its probe, which tmux and a
  detached zmx never do; Claude's status stays with hooks and its session file.
- **Ranking** (docs/ARCHITECTURE.md): a report outranks a state file and a screen heuristic whatever
  their age, and a hook at or after the report's time wins over it (`ProgramStatusRankingTests`).
  `done` shows as idle (like the Stop hook), `error` as failed, `blocked` as needs you with its kind
  (no kind → input). A screen-parsed dialog stays only while the report also says the agent waits.

## Streaming reply text (TAM-44, decided 2026-11-28)

The live card shows the agent's reply while it is written, as plain text with a caret; the final
transcript message replaces it. Sources, best first, verified by running the agents:
- **Claude Code: the `MessageDisplay` hook** (docs/versions/2026-11-28-claude-message-display-hook.md).
  Official and lossless, a paragraph at a time. Tamok's hook installer adds it next to the other events
  with a 2 s timeout, because Claude Code holds each batch until the hook answers; the host answers at
  once and never returns `displayContent`. The host keeps the text in memory only (8 KB per reply, 64
  sessions, 10 minutes) and sends it as `ServerFrame.streamingText` on the session's transcript
  subscription. The SDK's partial messages are not a source: they exist only for a session the SDK runs.
- **Codex: no official read-only source.** App-server deltas reach only a client of the app-server that
  runs the thread, and a TUI's app-server is in-process; the rollout has no deltas
  (docs/versions/2026-11-28-codex-streaming-sources.md). Revisit if users run Codex against the shared
  daemon (`codex --remote`).
- **Fallback for both: the screen** (`ScreenReplyText` in TamokClient, on the screen snapshots the app
  already receives): the last `⏺`/`•` text block above the prompt, hard wraps joined, tool blocks,
  dialogs, notices and status lines giving nothing. Screen scraping, so it is isolated, tested on real
  screens and negatives, and used only when no hook text exists.
Rejected: parsing the transcript (written only per finished message), and taking over a Codex thread
with `thread/resume` (writes to the user's session state).

## Workspace updates with Sparkle 2 (TAM-153)

Sparkle 2 and Hardmax-hosted distribution on Cloudflare R2 were adopted on 5 December 2026. The Mac package pins 2.10.1 exactly. Workspace uses the standard updater to verify, replace and relaunch the app. Scheduled checks show a quiet version notice. **View Update…** and **Check for Updates…** open Sparkle’s release notes and installation controls. Settings enables automatic checks by default, every four hours (`SUScheduledCheckInterval`), and leaves automatic downloads off. [Updater and settings](../apps/macos/Sources/TamokWorkspace/WorkspaceUpdates.swift) · [Settings defaults test](../apps/macos/Tests/TamokWorkspaceTests/BundledHostUpdateTests.swift)

The framework adds about 3 MB and four nested helpers. Releases require Developer ID signing, notarization, an Ed25519 key in the release owner’s Keychain, and a public HTTPS feed. The packaging step signs the nested code before the app. The release owner staples the DMG before generating the signed feed with the notes for that version. Checks use the feed URL and disable system profiling. [Packaging](../apps/macos/Distribution/build-dmg) · 

- **The bundled host:**
  - The host updates with Workspace, because it lives inside the app bundle (`Contents/Helpers/TamokHost.app`).
  - After the relaunch, Workspace restarts its own host job once (`launchctl kickstart -k`) when that job started
    before the bundled helper was put in place, by the helper's status-change time
    (`BundledHostInstallation.restartIfOutdated`). Without the restart, the job keeps running the replaced helper.
    The helper's creation date can't be used, because it comes from the build inside the archive.
  - The host keeps its pairings in Application Support, outside the app, so the restart keeps them.
- **Build configuration.** The release packager requires a 32-byte Ed25519 public key and reads the production feed from the app’s Info.plist. The development template leaves the key empty. Local fixture builds may supply a loopback feed and fixture key. [Release key check](../apps/macos/Tests/TamokWorkspaceTests/BundledHostUpdateTests.swift)
- **Verified locally, without any external resource:** `Distribution/check-update` builds versions 1 and 2 as
  ad-hoc signed candidates with a throwaway key and a feed on 127.0.0.1. It updates from one to the other through
  Sparkle's window and checks that the host job restarted and the paired device still authenticates.
  (verified against Sparkle 2.10.1 source)
- **Rejected:**
  - **An updater of our own on the TAM-129 release pipeline:** no dependency, but it re-implements the hard parts
    Sparkle already has: an atomic swap of a running app, quarantine handling, relaunch, interrupted downloads and the
    update window. That is more code to get wrong in the one path that can brick an install.
  - **Mac App Store:** the sandbox rules out the terminal and process work Workspace does and the bundled LaunchAgent
    host, and review delays every fix.
  - **Homebrew cask only:** no notice inside the app; users have to know to run `brew upgrade`.
- **Homebrew tap (adopted 2026-12-20, in addition to the DMG):** `hardmax-as/homebrew-tap` carries a `tamok` cask that
  installs the release DMG from GitHub Releases with `auto_updates true`, so Sparkle stays the updater. It buys a
  one-line install for people who manage apps with Homebrew; it costs a version and SHA-256 bump in the tap after each
  Workspace release. The official `homebrew/homebrew-cask` is for later, once the project meets its notability bar.
  - **Squirrel.Mac:** built for Electron apps, and little maintained.
  - **Manual DMG downloads (today):** no notice, and the host upgrade needs Disable and Enable by hand.
- **Release signing.** Hardmax AS provisions the update domain and bucket, manages the Ed25519 signing key, and notarizes official releases.

## Version checks on iPhone: App Store lookup and a static file (2026-12-21)

- **Choice:** the app asks Apple's public lookup (`https://itunes.apple.com/lookup?id=6840112966`) for the newest
  version and a static file on the product site (`https://tamok.dev/ios-version.json`, `{ "minimum": "1.0.0" }`) for the
  oldest version that may still write. At most one check a day, in the foreground, through an ephemeral `URLSession`
  without cookies, cache or redirects. On by default; **Settings → About → Check for updates** turns every request off.
  A newer version is one line in the inbox after it has been out for 24 hours. A version below the minimum may still
  read and stop agents, but not write (`WriteGate`). No new dependency, service or target.
- **What it buys:** people on an old version learn about it, and a security hole or a break with the host can be closed
  for phones that did not update by themselves. The newest version needs no upkeep: it is right the moment Apple
  releases it.
- **What it costs:** two requests to servers outside the user's network, which see the phone's IP address. A mistake
  in the file could block people, so it is bounded: the app ignores a minimum above the version Apple's lookup reports
  or one that needs a newer iOS than the phone has, ignores missing, malformed, oversized and late answers, and drops
  a requirement that nobody has confirmed for seven days. The site test also refuses a version the changelog has not
  released. A requirement reaches a phone at its next daily check, not at once. The lookup without a country answers
  for the US store, and naming the user's country would tell something about them; a new version can reach other
  countries up to a day later, so the steps in `apps/site/README.md` say when to raise it.
- **Kept for seven days:** both answers are stored together and replaced together, so a dropped connection neither lifts
  nor adds a requirement. A week outlasts a trip without internet; after that a phone that only reaches its own tailnet
  should not stay blocked by an answer nobody can confirm. Turning the switch off does not lift a requirement the phone
  already has.
- **Rejected:**
  - **A version endpoint on the notification Worker:** could count checks, but it is one more service to run, and a
    static file cannot collect anything.
  - **The host tells the app:** needs a protocol change, and a host may be older than the app it would judge.
  - **The minimum in the App Store metadata or release notes:** no structured field for it, and every change waits for
    review.
  - **Automatic App Store updates only (before):** nobody finds out when they are off, and a security fix cannot be
    required.
  - **A modal or a full-screen block:** hides the agents from someone who cannot download an app right now.
- **Sources:** the lookup answered on 2026-12-21 with `version`, `currentVersionReleaseDate` and `minimumOsVersion`
  (10 KB, no redirect). Tests: `AppUpdateRecordTests`, `AppUpdateClientTests`, `WriteGateTests`, `AppUpdatesTests`,
  `apps/site/test/ios-version.test.ts`.

## Rejected outright

- **A vendor relay in the default path** (Happy, Supaterm relay, Claude Remote Control as the
  transport): violates the governing sentence. Remote Control can still coexist on a user's Claude
  sessions.
- **Owning the agent process** (wrappers such as `happy claude`, a TUI attached via
  `codex --remote` by default): breaks existing terminal setups. A Codex "managed
  mode" may become opt-in later.
- **Resizing the user's PTY to the phone:** steals zmx leadership and reflows the Mac's view.

## Product Website (2026-12-02)

Use Astro to build the product site in `apps/site` as static HTML. This adds a
build dependency and a lockfile, and lets contributors change product copy and
the feature it describes in one review. The published files can live on any
static host. The homepage works without JavaScript. The documentation release
and hosting decision are tracked separately in TAM-76.

## Mac host distribution candidate (TAM-129, proposed)

Package the Workspace release executable and the existing host CLI in one Mac app. A nested
helper app gives the CLI its own executable identity and SwiftPM resource directory. The first
increment costs a local packaging and mounted-image check on each supported Mac architecture.
Use a separate fixture identifier and ad-hoc signing for this check. The production identifier,
signing and distribution require owner approval. [Candidate checks](../apps/macos/Distribution/)

The local candidate uses a per-user `SMAppService.agent(plistName:)` and a bundle-relative
`BundleProgram`. Enable checks the legacy installation and the developer port first. The new
service asks the OS for an ephemeral port and uses a bundle-specific Application Support folder.
Health requires the registered job’s PID, the packaged executable path, a single IPv4 loopback
listener owned by that PID and a successful Tamok health response. A temporary port allows a
local install to coexist with other listeners. To keep a Serve route working across restarts, the
service asks for the port it recorded last and falls back to a free one when that port is taken
(shipped). [Port record tests](../packages/host/Tests/TamokHostTests/BundledHostSetupTests.swift)

Disable unregisters the service and retains its data. Upgrades use explicit Disable before
replacement and Enable afterward. The lifecycle tests use a mock registrar. Real signing,
background approval, re-registration and upgrade behavior require fresh-user qualification.
[Lifecycle tests](../apps/macos/Tests/TamokWorkspaceTests/HostSetupTests.swift) ·
[Packaged helper check](../apps/macos/Distribution/check-dmg)

Offer phone pairing independently of the local terminal. Before issuing a code, verify that
Tailscale reports a running node, the HTTPS endpoint belongs to that node on its private
tailnet, Funnel is off there, and the root handler proxies to the expected loopback listener.
Route creation and removal need explicit user actions and ownership checks. Report conflicts
and approval requirements in Workspace. Use the host's one-use code for both QR and manual
entry. Qualify setup retries, macOS background approval and ownership across upgrades before
distributing a candidate to a tester.

Two existing CLI assumptions affect that work. The restart setting checks the developer
LaunchAgent's label in `SourceRegistration.runsUnderLaunchd`. It needs an ownership check for
the bundled service. `TailscaleServe.url(forLocalPort:statusJSON:)` selects a matching proxy
from the Web section alone. The setup UI must check node identity and HTTPS/Funnel state before
showing a pairing address. A fresh launchd environment also needs an absolute Tailscale CLI
location, including the signed app's CLI when a shell command is unavailable.
