# ARCHITECTURE — host, protocol, clients, adapters, push path, trust boundaries

**Status: implemented and shipping (Workspace `0.3.8`, Tamok for iPhone `1.0.9`, `tamok-host`, and `rosta`).** Technology choices are argued in `docs/STACK.md`; this file describes the architecture and trust boundaries (see also [tamok.dev/docs/architecture](https://tamok.dev/docs/architecture)).

## Picture

```text
 Your Mac or Linux host                                              iPhone
┌──────────────────────────────────────────────────────────┐        ┌──────────────────────────┐
│ Tamok Workspace (macOS) · rosta · tmux · zmx · Zellij    │        │ Tamok iOS app (SwiftUI)   │
│  WezTerm · kitty · cmux · herdr · Rex · OpenCode · Pi    │        │  session list / detail   │
│  Claude Code · Codex · Antigravity (Gemini) · Kimi       │        │  chat · terminal · diff  │
│        ▲ read: files, CLIs, sockets      ▲ hooks (Unix)  │        │  approval cards          │
│        │ write: only on a client tap     │               │        │  composer (+ voice)      │
│ ┌──────┴─────────────────────────────────┴─────────────┐ │  WS    │                          │
│ │ tamok-host (bundled LaunchAgent or standalone)        │◄├────────┤  Keychain: host pairing  │
│ │  16 session adapters + 6 rich agent adapters          │ │tailnet │  Live Activity, widgets  │
│ │  session registry + status model (event-sourced)     │ │ only   └────────────▲─────────────┘
│ │  API: WebSocket (snapshot + deltas), HTTP for pair   │ │                     │ APNs push
│ │  auth: tailscale whois → allow-listed login          │ │                     │ (metadata only)
│ │  audit log of every write                            │ ├──── HTTPS/2 ───► Apple APNs
│ │  push sender (APNs token auth, opt-in)               │ │
│ └──────────────────────────────────────────────────────┘ │
└──────────────────────────────────────────────────────────┘
 later: more hosts (Mac mini) → the app connects to each and merges the lists
```

## Components

**`tamok-host`** (one per Mac, runs as the user, never as root):

- **Adapters.** Each source sits behind one interface (`SessionSource`): `discover()`,
  `observe(id) → AsyncStream<Event>`, `screen(id)`, `transcript(id, cursor)`, and the write
  methods `send(id, text)`, `key(id, key)` and `answer(id, approval)`. Each adapter declares
  what it can do (`capabilities`).
  - Two kinds of source:
    - **multiplexer** sources (zmx, herdr, tmux, Rex) know terminals, screens and how to type;
    - **agent** sources (Claude Code, Codex, OpenCode) know conversations, status and approvals.
  - A session in the app is a terminal joined to the agent running in it, matched by the process
    tree and cwd as the prototype does, or by labels where the multiplexer has them (zmx labels,
    herdr metadata).
- **Status model.** Each session gets one state: `working | needsYou(reason) | idle | done | failed | unknown`.
  - Signals, strongest first:
    1. agent hooks (`PermissionRequest`, `Notification`, `Stop`, `StopFailure`), delivered by command hooks through a verified Unix socket;
    2. OSC 7501 program status, where the multiplexer exposes it (tmux through a control-mode client;
       zmx drops it), outranking 3 and 4 whatever their age; a hook at or after a report wins;
    3. agent state files (`~/.claude/sessions/<pid>.json` `status`);
    4. transcript heuristics, last and flagged as such.
  - Every transition is an event with a monotonic sequence number.
  - Kimi Code (2.9 and later): the process sets its title to `kimi-code`, which hides its arguments, so the host
    counts it as the TUI only once its terminal has been in raw mode (`KimiProcessTests`). It is matched to a
    session by the marker it keeps there while the session is open, also when idle:
    `~/.kimi-code/sessions/<workspace>/<session>/presence/<pid>-<uuid>.json`, with the pid and start time. The
    folder is never used, and markers in two sessions give no chat (`KimiEnricherTests`). The title comes from
    `state.json`; state, model and chat come from `agents/main/wire.jsonl` (`KimiWireTests`). In rosta, Kimi's own
    OSC 7501 report gives the state; it sends none in tmux or Zellij. Tamok types only while Kimi's input box is on
    the screen, because every panel replaces it (`KimiPromptTests`). `KimiLiveTests` runs all of this against the
    real program with a scripted model.
  - Subagents: the main agent can end its turn while subagents (Claude Code's Agent tool, often in the
    background) still run. The host counts them from `SubagentStart`/`SubagentStop`, the subagents' own hook
    events and the running `background_tasks` of a main `Stop`, and sends the count as the optional
    `activeSubagentCount` without changing the session's state. A subagent silent for 30 minutes and `SessionEnd`
    drop it, as does a new prompt where the agent forwards `UserPromptSubmit` to the host (Codex; Claude Code's
    `Stop` list resets it instead) (`SubagentActivityTests`); the Workspace sidebar keeps an idle or done session's
    working ring while the count is above zero (`SidebarSubagentActivityTests`).
- **API.**
  - One WebSocket per client. On connect, the client sends `hello{protocolVersion, lastSeq}`;
    the host answers with a snapshot or with the deltas since `lastSeq`.
  - Frames are JSON, encoded with the shared Swift `TamokProtocol` package (see STACK.md).
  - Terminal screens go as snapshots (cells/rows at the host's columns) plus row diffs, never as
    raw PTY bytes. That makes the phone a viewer that never resizes the PTY.
  - Writes are request/response frames with an idempotency key.
  - Send now: a Claude Code message sent while the agent works is `.queued` from its `enqueue` row until
    its `dequeue` or `remove` (`ClaudeQueueTests`). Sessions with the `.sendQueuedNow` capability, which only Claude
    Code sessions with keys and a transcript get, offer it after a confirmation. The host presses `ctrl+x ctrl+s`
    only while the session works and never resends the text (`SendQueuedNowWriteTests`, `SendNowModelTests`,
    `SendNowUITests`).
  - Each connection's outgoing frames wait in one bounded outbox. A newer screen, streaming reply or
    transcript replace supersedes the queued one; receipts keep their order. A reader that falls past
    the byte or frame budget, or a send stalled for 30 s, closes the connection, and the client resumes
    from a snapshot (`OutboxTests`).
  - A session's transcript always gets an answer. Every transcript frame is measured as
    encoded and fits the 256 KiB frame limit; an entry too large on its own is trimmed by bytes
    (`TranscriptFrameTests`, `LongTranscriptTests` with a generated 16 MB conversation). When the
    session has no transcript, three reads fail, or one read passes a 20 s deadline, the host sends
    `transcriptUnavailable` and keeps polling; the next good read sends a full replace
    (`TranscriptStreamTests`). Subscriptions for the same session share one in-flight adapter read. Each subscription has one
    deadline per poll and releases its observer on cancellation. The app fits recovered entries to the wire
    byte limit and shows partial history with Retry until a complete replacement arrives. It distinguishes
    "No messages yet" from loading and
    subscribes again when a frame was unreadable or the transcript fell a minute behind its session's
    last activity, at most every two minutes (`TranscriptDeliveryClientTests`,
    `TranscriptErrorUITests`).
  - "Load earlier messages" pages a transcript on demand: `readTranscriptPage(before:)` answers with
    the newest entries older than the oldest one the app holds that fit one frame, at most 100, then one
    `writeResult`. The host rereads the transcript with a wider tail (8, 16, 32, then 64 MiB from the end) and
    goes no further back than that (`TranscriptPagingTests`, `LongTranscriptTests`, `TranscriptPageHostTests`).
    A record without a provider ID uses its absolute byte offset and a digest of the complete JSON line. A wider
    read or an append preserves that cursor, including when two messages have identical text. The host admits one
    page read per session and four across all connections until the reads return (`TranscriptPagingTests`).
    The app prepends each complete page without duplicates and keeps paged history through a later replace. A
    partial page leaves the cursor in place and offers Retry (`TranscriptPageClientTests`,
    `TranscriptLoadEarlierUITests`).
- **Parking.** From the iPhone or Workspace inbox, the user can park a session until they unpark it, or
  snooze it until a time ("Later Today" is three hours, "Tomorrow Morning" is 09:00, or a chosen time within 30
  days).
  - The host keeps the state per user in `parking.json` (0600) and sends it to every paired device in
    `SessionSummary.parking`. Parking is a write to host state, with the usual device, rate and audit checks
    (`parkSession` and `unparkSession` audit kinds). It never stops, signals or types into the agent.
  - The host clears it when the snooze ends, and at once when the agent needs the user: a permission, a question,
    an input prompt, or a failure after it was parked. A session that needs the user cannot be parked.
  - Inboxes move parked sessions into a collapsed Parked group at the end of every mode. Hosts without parking omit
    the `.park` capability, and clients then offer no parking.
  - Tests: `ParkingTests` (host), `ParkingClientTests` (layout and demo host), `ParkingFixtureTests` (wire),
    `SidebarParkingTests` (Workspace) and `InboxParkingUITests` (iPhone).
- **Auth.**
  - The client API listens on loopback behind Tailscale Serve. Installed command hooks use a separate user-private Unix socket. Each endpoint checks the peer UID and executable using the kernel audit token.
  - Every connection is checked with `tailscale whois` and allowed only for the configured login
    and untagged devices.
  - Pairing adds a per-device token stored in the iPhone Keychain, so a stolen tailnet node alone
    cannot write.
  - No Funnel, no public listener, ever.
- **Push sender** (opt-in): signs an APNs JWT with Hardmax AS's `.p8` key for the token's
  environment from the macOS Keychain and posts to `api.push.apple.com` (production) or
  `api.sandbox.push.apple.com` (sandbox) over HTTP/2.
  - The phase 1 payload holds only a generic alert ("Claude needs you" / "Codex failed", "on
    <host>"), the host name and the opaque session reference (`PushReference`, SHA-256 prefix of the session id). No session title, repo, transcript or code
    (`PushPayloadTests`).
  - The device token is registered by the app over the WebSocket, with its build's APNs
    environment, on every connect (`HostConnectionPushTests`).
  - No push goes out for a session a connected app reports as open (`ClientFrame.viewing`,
    `SessionPresence`); an opt-in "done" push (`pushDone`) follows working → idle after ≥ 10 s;
    Settings can ask for one test push to that phone only, rate-limited and audited
    (`PushDoneAndPresenceTests`, `PushOverWebSocketTests`).
- **Audit log:** an append-only JSONL file under `~/Library/Application Support/Tamok/` recording
  every write (time, device, session, kind, byte count, never the text by default). A write records
  its intent (`requested`, synced to disk) before any effect and its outcome after. A write whose intent
  cannot be stored is refused with no session input; an outcome that cannot be stored never turns an
  applied write into a refusal (`AuditIntentTests`).

**iOS app:**

- SwiftUI with an observable store per host connection (see STACK.md for the architecture choice).
- Screens (Phase 1):
  - host pairing;
  - session list (grouped; "needs you" first);
  - session detail with Chat / Terminal tabs, the composer and the approval card;
  - settings.
- Terminal view: a read-only renderer of host snapshots (SwiftTerm or a light custom view; see
  STACK.md).
- Push: asks for permission only after pairing, behind a one-screen explanation; registers for
  remote notifications on every launch once allowed. A tapped notification opens its session (the
  `PushReference` is matched against the known sessions, waiting ≤ 5 s for a snapshot after a cold
  launch); a push for the session on screen shows no banner (`PushCoordinatorTests`,
  `PushRoutingTests`, `PushUITests`). Phase 4: Approve/Deny from the lock screen require device
  unlock (`.authenticationRequired`) and are sent as a normal write.

**Shared `TamokProtocol` Swift package:** wire types, versioning, golden JSON fixtures, and the
contract tests that both host and app run.

## Trust boundaries and rules

1. **Session data is untrusted input** (non-negotiable 3):
   - transcripts and screens are parsed with size caps (per line, per file read, per frame) and
     timeouts;
   - assistant replies render safe Markdown with `https`-only links (`AssistantMarkdownView`,
     blocking `javascript:`, `file:`, and non-HTTPS schemes; tests: `AssistantMarkdownTests`), and
     screens strip OSC 8/52, titles and resize sequences with `VTSanitizer` before the terminal view
     (tests: `VTSanitizerTests`);
   - the app caps session text again on arrival (`HostStore`, `WireLimits`), whatever the host sent;
   - the host never executes or fetches anything found in them, and never logs their contents.
2. **Writes need a tap.** The app sends a write only from an explicit user action. The host
   refuses writes without a paired device token and logs every one. No auto-approve, no
   background typing, no scheduled input.
   **A model switch after the turn** is the one write that waits: the tap on "Switch when this turn ends" chooses one
   model and effort plan for one session, and the host keeps it (`SessionRegistry+ModelSchedule.swift`). It types the
   plan only when the same agent, conversation and terminal are idle with an empty input line, through the same checks
   as an immediate switch, audited as the phone's device. It drops the plan when anything else changed, after 15
   minutes or on cancel, and never answers a prompt (`ModelScheduleTests`).
   **Live typing** is the one write that follows keystrokes rather than a single tap, so it has
   narrower rules. The app sends an edit only from the user's own change to a session's composer while
   it has focus, the app is in the foreground and the host is connected. Each edit carries the whole
   draft with a draft id, the terminal instance and a sequence number (`ClientFrame.liveDraft`). The
   host keeps what it typed for the draft in memory only. It types backspaces back to the first changed
   character and the rest as plain characters, never Enter or a control character. A draft stops at the
   first line break, emoji, combining mark or after 2000 characters (`LiveDraftText.mirrored`). Edits
   older than the last one, for another terminal instance or for an unknown draft are refused without
   input. So are edits to sessions that hold a prompt, need an answer, have an unknown state or are
   switching model, or that do not take keys (`.sendKeys`). In zmx, edits go through the checks every
   zmx write uses: the selected generation, the verified terminal instance, and one verified peer for an
   edit and its Enter, so a replaced terminal receives nothing. The source also checks the typed text
   against the composer grammar and reads the screen right before typing. It refuses when a dialog is on
   the screen, or when the capture failed or was cut at its byte limit, which can drop a dialog at the
   bottom. Only Send presses Enter (`ClientFrame.submitLiveDraft`). It types the rest of a typeable draft,
   or backspaces the typed part and pastes the whole message. Edits have their own rate limit instead of
   the five-per-ten-seconds write limit. Like other writes, they record their audit intent before typing
   and their outcome after, with sizes and backspace counts, never text. zmx sessions running Claude Code
   or Codex take live typing; other sources keep the draft on the phone until Send. Tests:
   `LiveDraftTests`, `LiveDraftHostTests`, `LiveDraftZmxTests`, `LiveDraftStoreTests`,
   `LiveDraftTrackerTests`, `LiveTypingModelTests`.
3. **Network:** tailnet only, identity-checked per connection; outbound calls are strictly opt-in
   (direct APNs or opt-in encrypted push relay, opt-in Sentry EU crash reporting, explicit Send
   Feedback), except version checks, which are on by default and can be turned off: Sparkle on macOS,
   and on iPhone two plain GET requests at most once a day in the foreground, to
   `itunes.apple.com/lookup` for the newest version and `tamok.dev/ios-version.json` for the required
   one. They carry no parameters or headers about the user, sessions, hosts or device, no cookies, and
   have a 10 s timeout and a size cap; the demo and Debug builds never send them. Tests:
   `AppUpdateClientTests`, `AppUpdatesTests`.
   **A required version** closes the app's `WriteGate`, which sits in front of every WebSocket frame
   (`GatedTransport`) and in the HTTP and tunnel clients. Reads and Stop (Esc) still go through. It
   never closes for a version that Apple's lookup (which answers for the US store) does not report
   or that needs a newer iOS than the phone has, and opens again a week after the last confirmed
   answer. The wire protocol and the host know nothing about it. Tests: `WriteGateTests`,
   `AppUpdateRecordTests`.
4. **The user's setup is not ours:**
   - Tamok does not redirect `~/.claude`, `CLAUDE_CONFIG_DIR`, `~/.codex` or `CODEX_HOME`;
   - its hooks are added with a marker, removed cleanly, and coexist with Njunis's and Orca's
     (both present on this Mac today);
   - it never kills or restarts an agent.
5. **Secrets:** the APNs key and pairing secrets live in the macOS Keychain and the iOS Keychain,
   CI secrets in GitHub; nothing in the repo or logs.
6. **Files:** attachments from the phone are stored only in the host's data directory
   (`attachments/<session>/`, 0700/0600), typed by magic bytes, capped at 20 MB, audited once each with
   name and size (never contents), and purged after the retention setting. File previews (`readFile`) are
   reads limited by `FileAccessPolicy`: the session's worktree (never `/`, the home folder or a parent of
   it), its attachments folder, and temporary files its transcript names; dotfiles, keys, keychains,
   credentials and symlinks out of those roots are refused, and the file is opened with `O_NOFOLLOW`.
   Tests: `FileAccessPolicyTests`, `AttachmentStoreTests`, `AttachmentHostTests`.

## Fixture mode (tests and demos)

`tamok-host --fixtures <dir>` starts throwaway zmx/herdr sessions running scripted fake agents
(small scripts that print transcript lines, emit hook calls to the host, show a permission
prompt, wait for input and exit). The E2E suite in the Simulator runs against this; App Review can
use the same mode as a demo.

Today `tamok-host serve --fixtures` serves an in-memory `FixtureSource` (two sources, four
sessions, a pending permission; it records every write and reacts to it). The host's integration
tests drive the real server against it (`packages/host/Tests/TamokHostTests/HostServerTests.swift`).
Scripted agents in throwaway zmx/herdr sessions come with the real adapters.

## Verified agent and multiplexer notes

Verified from installed binaries and session files:
- Claude Code `PermissionRequest` HTTP hooks can answer allow/deny natively.
- Claude's messaging socket is for messages between sessions, not user input.
- Codex hooks are command-only and must be approved in `/hooks`.
- Tamok watches `zmx` screens via bounded `history --vt --screen` snapshots without attaching as a size-controlling client (`zmx tail` strips ANSI).
