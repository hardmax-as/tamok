# Tamok

![Tamok — Your agents, your machines, your network.](docs/media/banner.svg)

**A native cockpit for the coding agents running on your own machines.** Tamok Workspace on the Mac runs your terminals, worktrees and agents. Tamok for iPhone shows which agent needs you and lets you read, review and answer from anywhere. Everything travels directly over your own Tailscale network.

[tamok.dev](https://tamok.dev) · [Download for Mac](https://tamok-notify.hardmax.no/v1/download/macos/latest?source=readme) · [Releases](https://github.com/hardmax-as/tamok/releases/latest) · [iPhone app](https://apps.apple.com/app/id6840112966) · [Docs](https://tamok.dev/docs) · [Demos on YouTube](https://www.youtube.com/@tamokapp) · [Issues](https://github.com/hardmax-as/tamok/issues)

<img src="docs/assets/workspace-dark.webp" alt="Tamok Workspace on macOS in Polarnatt dark mode: a worktree sidebar with repositories, branches, live Claude and Codex badges, SSH Worktrees and Remote Macs; a live Claude Code session fixing a login redirect loop; the syntax-highlighted Changes diff inspector with Unified and Split views plus Commit, Push and Open PR; and live Claude, Codex and Gemini usage limits in the status bar.">

Start Claude Code, Codex, Antigravity (Gemini), OpenCode or Pi in a Workspace tab, in tmux, in zmx or in a plain terminal. Kimi Code works too. Tamok finds the session, tracks whether it is working, waiting or done, and alerts your Mac and iPhone when it needs you. You read the conversation, the live terminal, the diff and the CI checks, then answer with one explicit tap. Tamok watches freely, but it never types into a session on its own.

**Watch:** [Full walkthrough (1:15)](https://youtu.be/8zY42ft-25E) · [50-round footprint benchmarks (0:39)](https://youtu.be/52nHYtfE4cg) · [rosta terminal backend in Zig (0:47)](https://youtu.be/BgbbyZfSVnQ)

## Why Tamok

- **Native on both ends.** Tamok Workspace is SwiftUI + AppKit with Liquid Glass on macOS 26+, and Tamok for iPhone is a native SwiftUI app on the App Store. Across 50 balanced clean-profile rounds on Apple M5 Pro, Workspace idles at **46.2 MiB in 1 process, 0.04 % CPU and 0.5 wakeups/s** (**51.2 MiB** across 2 processes with `tamok-host`). [Desktop benchmark](docs/M1-BENCHMARKS.md#clean-profile-desktop-footprint)
- **rosta keeps sessions alive.** rosta is Tamok's bundled open-source terminal backend, written in Zig on top of `libghostty-vt` and named after Rostadalen in Målselv, the valley next to Tamokdalen. Each shell gets its own keeper, which survives Workspace quits and in-app updates. On a neutral cloud Apple Silicon VM, a rosta keeper used **1.02–1.05 MiB per session** with **0.219 ms p50 echo latency**. [rosta](#rosta)
- **Agnostic by design.** One adapter interface covers rosta, tmux, zmx, Zellij, cmux, kitty, WezTerm, herdr, Rex, Orca, SupaCode, T3 Code, Paradev and plain terminals. Claude Code, Codex, Antigravity (`agy`), OpenCode and Pi get full structured adapters, Kimi Code shows status and chat, and 25 more agent CLIs are recognized by process. [Works with](#works-with)
- **Explicit control.** Reading state is always passive. Sending text, approving a tool call, starting an agent or merging a PR takes a click or tap every time, and approvals show the complete request before Allow appears. [Control loop](#how-tamok-works)
- **Free, open source and private.** Apache-2.0. The host runs on your Mac or Linux machine, your phone connects over your own tailnet, and session data stays on your network. Push notifications through the optional relay carry only a generic alert or an end-to-end encrypted preview.

## Get Started

| Platform | Install |
|---|---|
| **Mac** (macOS 26+, Universal2) | [Download the notarized DMG](https://tamok-notify.hardmax.no/v1/download/macos/latest?source=readme) ([GitHub Releases](https://github.com/hardmax-as/tamok/releases/latest)), drag Tamok Workspace to Applications and open **Local Host Setup…**. rosta and `tamok-host` are bundled, and updates arrive through signed Sparkle releases. Or with Homebrew: `brew trust --cask hardmax-as/tap/tamok && brew install --cask hardmax-as/tap/tamok`. Tested on Apple silicon; Intel hardware is untested. |
| **iPhone** (iOS 26+) | [Tamok on the App Store](https://apps.apple.com/app/id6840112966). Scan the pairing QR code from **Local Host Setup**, or tap **Try the demo** to explore with sample sessions. |
| **Linux host** (preview, `x86_64` / `aarch64`) | Build `tamok-host` from source. [Linux notes](docs/LINUX.md) |
| **Network** | Your own free [Tailscale](https://tailscale.com) account on both devices, with MagicDNS and HTTPS certificates turned on. |

Full walkthrough: [Installation](https://tamok.dev/docs/installation) · [Quickstart](https://tamok.dev/docs/quickstart) · [Support](https://tamok.dev/support)

## How Tamok Works

![Tamok architecture: on your Mac or Linux host, Tamok Workspace, rosta sessions and coding agents connect to tamok-host, which discovers sessions through adapters and hooks and serves a WebSocket API. Tamok for iPhone connects directly over Tailscale, with an optional push relay that carries only a generic alert or an end-to-end encrypted preview.](docs/assets/tamok-architecture.webp)

**Tamok Workspace** draws terminals, tabs, splits and the inspector. **rosta** keeps each shell running when a viewer disconnects. **`tamok-host`** discovers sessions across every adapter, follows agent state through official hooks and OSC 7501 status first and transcripts second, and serves paired clients over loopback and `tailscale serve`. The protocol and client packages are shared by the Mac and iPhone apps. [Architecture](docs/ARCHITECTURE.md) · [Stack decisions](docs/STACK.md) · [Fixture host end-to-end tests](apps/ios/TamokUITests/FixtureHostE2EUITests.swift)

![The control loop in four steps: an agent pauses to request Bash or Edit and tamok-host detects it through a hook or OSC 7501; Tamok pushes an alert to the iPhone and the Mac Dock badge and clears it silently once resolved; you read the chat, diff and CI checks without writing anything; you tap Allow once, Deny or Send reply, and the action runs locally in rosta on your Mac.](docs/assets/tamok-control-loop.webp)

## At the Mac: Tamok Workspace

- **Terminals that stay put.** Metal-rendered SwiftTerm tabs paced by `CVDisplayLink`, split panes, tear-off windows, and direct in-process rosta sessions with no attach process per tab. Press `⇧⌘T` to reopen a closed tab with its history. [Detached window tests](apps/macos/Tests/TamokWorkspaceTests/DetachedWindowTests.swift) · [Ergonomics tests](apps/macos/Tests/TamokWorkspaceTests/P03ErgonomicsTests.swift) · [Default backend tests](apps/macos/Tests/TamokWorkspaceTests/LocalRostaBackendTests.swift)
- **Worktrees first.** A worktree sidebar with PR and CI badges, filters, pinning and archiving. New worktrees can copy your ignored and untracked files (such as `.env`) with instant APFS `clonefile` copies, and direct SSH worktrees open `ssh -t` tabs through your own `~/.ssh/config`. [Worktree tests](apps/macos/Tests/TamokWorkspaceTests/LocalWorktreeTests.swift) · [SSH worktree tests](apps/macos/Tests/TamokWorkspaceTests/SSHWorktreeTests.swift)
- **Review without leaving the app.** A syntax-highlighted Unified or Split diff with inline line comments that go to the focused agent, a Files inspector with Git status, and Commit, Push & Open PR that respects your hooks and never force-pushes. [Diff review tests](apps/macos/Tests/TamokWorkspaceTests/DiffInspectorTests+Review.swift) · [Comment tests](apps/macos/Tests/TamokWorkspaceTests/InspectorDiffCommentTests.swift) · [Git action tests](apps/macos/Tests/TamokWorkspaceTests/WorktreeGitActionsTests.swift)
- **A live PR and CI inspector.** Merge, Mark Ready for Review, Close, Re-run Failed Jobs and Copy Failed CI Logs into the terminal. Merge and Close ask for confirmation first. [Pull request action tests](apps/macos/Tests/TamokWorkspaceTests/PullRequestActionsTests.swift)
- **Repository scripts behind a trust gate.** A repository's `tamok.json` can define setup and run scripts (`⌘R` to run, `⌘.` to stop). Tamok asks before running a new or changed file. [Trust gate tests](apps/macos/Tests/TamokWorkspaceTests/P03ErgonomicsTests.swift)
- **Stay on top of many agents.** macOS notifications and a Dock badge with hierarchical rules (global, repository, worktree or tab) plus one-shot **Ping Once When Done**, the Command Palette (`⌘P`) for PRs, files and lines, Broadcast (`⇧⌘B`) to send one reviewed message to several agents whose input line is empty, and Keep Awake while agents work. [Notification tests](apps/macos/Tests/TamokWorkspaceTests/WorkspaceNotificationsTests.swift) · [Scoped notification policy tests](packages/host/Tests/TamokHostTests/ScopedNotificationPolicyTests.swift) · [Broadcast tests](apps/macos/Tests/TamokWorkspaceTests/WorkspaceBroadcastTests.swift) · [Keep Awake tests](apps/macos/Tests/TamokWorkspaceTests/HostKeepAwakeTests.swift)
- **Usage limits and local models.** Live Claude, Codex and Gemini limits in the status bar, per named account. A Local Models launcher finds Ollama, LM Studio, MLX LM and `llama.cpp`. [Usage tests](apps/macos/Tests/TamokWorkspaceTests/WorkspaceUsageTests.swift) · [Local model launcher tests](apps/macos/Tests/TamokWorkspaceTests/AgentBreadthAndLocalModelLauncherTests.swift)
- **Opt-in voice controls.** On-device dictation, opt-in Auto-Send with a cancelable countdown, per-session Hands-Free mode (with built-in mic pinning to keep AirPods audio in stereo), and Read Aloud under **Settings → Voice** (off by default). [Workspace voice tests](apps/macos/Tests/TamokWorkspaceTests/WorkspaceVoiceTests.swift)
- **Optional time tracking with [Njunis](https://njunis.app) (also by Hardmax AS).** If you bill agent work to clients, install the local-first Njunis tracker from onboarding or Settings with one verified click, or skip it. [Njunis tests](apps/macos/Tests/TamokWorkspaceTests/NjunisIntegrationTests.swift)

[Mac setup and controls](apps/macos/README.md) · [Keyboard shortcuts](https://tamok.dev/docs/shortcuts)

## On iPhone: Tamok

<table>
  <tr>
    <td align="center"><b>Inbox</b></td>
    <td align="center"><b>Conversation</b></td>
    <td align="center"><b>Changes</b></td>
  </tr>
  <tr>
    <td>
      <img src="docs/assets/iphone-inbox-dark.webp" width="230" alt="Tamok for iPhone Compact Cockpit inbox in Polarnatt dark mode: two paired Macs, unified Claude and Codex usage limits and Today pulse bar, and sessions grouped under Needs you, Failed, and Working.">
    </td>
    <td>
      <img src="docs/assets/iphone-chat-dark.webp" width="230" alt="A Claude conversation in Polarnatt dark mode with collapsed tool calls and a permission card showing the exact command, npm test, with Deny and Allow once buttons.">
    </td>
    <td>
      <img src="docs/assets/iphone-changes-dark.webp" width="230" alt="Branch, checks and changed files in the session's worktree in Polarnatt dark mode.">
    </td>
  </tr>
</table>

- **An inbox of who needs you.** Compact Cockpit inbox with an expandable usage and activity summary, sessions grouped by status, pinning, park and snooze, inbox groups that sync across devices, and per-scope notification rules. Alerts clear themselves once the session is resolved. [Delivered alert cleanup tests](apps/ios/TamokTests/DeliveredPushCleanupTests.swift) · [Notification rules tests](apps/ios/TamokTests/KeepAwakeAndNotificationRulesTests.swift) · [Parking tests](apps/ios/TamokUITests/InboxParkingUITests.swift)
- **Read before you act.** Chat with Markdown, syntax-highlighted code blocks and native text selection, a live sync indicator (`Syncing…` / `Up to date` / `Live`) with an offline/reconnecting banner, the live terminal, and the diff with inline line comments that land in the composer. [Markdown tests](apps/ios/TamokTests/AssistantMarkdownTests.swift) · [Chat sync tests](apps/ios/TamokTests/ChatSyncStatusTests.swift) · [Diff comment tests](apps/ios/TamokTests/DiffReviewCommentTests.swift)
- **Answer with one tap.** Hook-backed approval cards show the complete requested command or tool invocation bound to that call. Complete terminal-screen permission prompts can also be approved once in Chat, or — when a prompt requires direct terminal interaction — Tamok opens a guided path straight to the live Terminal with the exact keystroke to press. Standing "don't ask again" choices and one-tap push approvals remain blocked. [Approval tests](apps/ios/TamokTests/SessionDetailModelTests.swift) · [Guided live-terminal approval tests](apps/ios/TamokTests/LiveTerminalApprovalGuidanceTests.swift) · [Screen dialog tests](packages/host/Tests/TamokHostTests/ScreenDialogTests.swift)
- **Switch models live.** Change model and reasoning effort for Claude Code, Codex and Antigravity when a writable session is ready, or start a new agent from the launcher. [Model picker tests](apps/ios/TamokTests/ModelPickerPolicyTests.swift)
- **Voice, on device.** Dictate a reply with on-device speech recognition and one-tap **Stop & Send**, or have answers read aloud with Apple voices (voice picker plus Lock Screen and Control Center controls). Sending takes a tap by default; opt-in **Auto-Send** (cancelable countdown with safety guardrails) and per-session **Hands-Free** mode for AirPods can be turned on in Settings and never approve permission prompts. [Voice tests](apps/ios/TamokTests/VoiceModelTests.swift) · [Auto-Send & Hands-Free tests](apps/ios/TamokTests/VoiceAutoSendAndHandsFreeTests.swift)
- **Sends survive the background.** A message finishes sending after you leave the app, and Retry asks the host first so nothing is delivered twice. [Background send tests](apps/ios/TamokTests/BackgroundSendTests.swift)

<img src="docs/media/iphone-walkthrough.gif" width="270" alt="Tamok for iPhone opens a waiting Claude session from the Compact Cockpit inbox, reviews the requested command, taps Allow once, and receives a syntax-highlighted Markdown reply.">

## rosta

rosta is the terminal backend behind every new Workspace tab, and a standalone `rosta` CLI with `zmx`-compatible commands (`new`, `attach`, `send`, `run`, `wait`, `tail`, `history`, `ls --json`, …), pane splits and saved layouts. Each session is one small Zig keeper that owns a pseudoterminal and tracks the terminal grid with `libghostty-vt`, so a crash affects only that session. Workspace attaches in-process. The CLI hands off to a native C `rosta-attach` client. Release keepers accept Hardmax-signed peers under the hardened runtime; see [Building with your own Apple team](CONTRIBUTING.md#building-with-your-own-apple-team) to sign with your own team or use `zmx`/`tmux` without signing. Existing `zmx` sessions stay discovered and attachable. [Keeper source and setup](prototypes/keeper-m0/README.md) · [Host upgrade recovery test](packages/host/Tests/TamokHostTests/KeeperHostUpgradeTests.swift) · [Layout and split tests](packages/host/Tests/TamokHostTests/RostaLayoutAndSplitTests.swift) · [Signing tests](packages/host/Tests/TamokHostTests/KeeperSigningTests.swift)

**Nine multiplexers on a neutral GitHub-hosted Apple Silicon VM** (`macos-26`, Apple M2 Pro Virtual, 3 sessions aged 300 s detached and 300 s attached per backend, 4 balanced rounds × 1,000 keys, 36,000 timed keystrokes, 0 failures):

| Backend | Detached | Attached | Attached total, incl. relay | Echo p50 | Echo p95 | Echo p99 |
|---|---:|---:|---:|---:|---:|---:|
| **rosta** | **1.02 MiB** | **1.05 MiB** | **11.69 MiB** | **0.219 ms** | **0.329 ms** | **0.374 ms** |
| `zmx 1.0.2` | 2.60 MiB | 2.61 MiB | 14.49 MiB | 0.244 ms | 0.422 ms | 0.494 ms |
| `zmx 0.8.1` | 2.58 MiB | 2.57 MiB | 14.34 MiB | 0.344 ms | 0.493 ms | 0.562 ms |
| `tmux 3.8` | 2.90 MiB | 2.85 MiB | 16.30 MiB | 0.358 ms | 0.505 ms | 0.619 ms |
| `screen 5.0.3` | 1.34 MiB | 1.35 MiB | 13.30 MiB | 0.208 ms | 0.372 ms | 0.443 ms |
| `zellij 0.46.1` | 22.17 MiB | 21.66 MiB | 43.31 MiB | 0.431 ms | 0.610 ms | 0.728 ms |
| `dtach 0.9`¹ | 0.75 MiB | 0.75 MiB | 12.39 MiB | 0.146 ms | 0.290 ms | 0.351 ms |
| `abduco 0.6`¹ | 0.70 MiB | 0.70 MiB | 12.40 MiB | 0.149 ms | 0.287 ms | 0.393 ms |
| `shpool 0.11.7`¹ | 4.04 MiB | 4.09 MiB | 17.28 MiB | 0.149 ms | 0.240 ms | 0.290 ms |

¹ No terminal state is kept (no VT emulation), so a reattaching client cannot redraw the screen.

rosta had the lowest attached total of all nine and the lowest p95 and p99 of the multiplexers that keep terminal state. In Workspace, 16 rosta tabs across 40 worktrees used **160.4 MiB in total**, including keepers and shells, against 438.1 MiB for SupaCode and 205.9 MiB for Tamok on `zmx`, with **16.8 ms key-to-glyph p50**. [Cloud VM results](docs/M1-BENCHMARKS.md#neutral-cloud-apple-silicon-multiplexer-suite) · [16-tab workload](docs/M1-BENCHMARKS.md#heavy-16-tab-desktop-workload) · [Benchmark methodology](https://tamok.dev/docs/benchmarks)

### Desktop footprint

Clean isolated profiles, **50 balanced AC-power rounds** (500 measurements, 0 failures) on Apple M5 Pro. Every Electron app ran with a fresh `--user-data-dir`. Idle RAM reflects baseline process overhead rather than active multi-tab workload; see the [16-tab workload](docs/M1-BENCHMARKS.md#heavy-16-tab-desktop-workload) and [full methodology, CIs and caveats](docs/M1-BENCHMARKS.md#clean-profile-desktop-footprint).

| App | Stack | Processes | Idle RAM (median) | Idle CPU | Wakeups/s |
|---|---|---:|---:|---:|---:|
| Tamok Workspace | Native SwiftUI + AppKit | 1 | 46.2 MiB (`±0.14`) | 0.04 % | 0.5 |
| Tamok full stack *(Workspace + `tamok-host`)* | Native Swift | 2 | 51.2 MiB | 0.90 % | 2.5 |
| SupaCode | Native SwiftUI + `libghostty` | 1 | 83.1 MiB (`±0.06`) | 0.18 % | 6.4 |
| OpenCode Desktop 2.6.6⁶ | Native Rust | 1 | 85.1 MiB³ (`±1.85`) | 0.44 % | 13.3 |
| Herdr | Native SwiftUI / Rust | 1 | 88.6 MiB² (`±0.04`) | 0.40 % | 9.3 |
| cmux | Native AppKit + `libghostty` | 2 | 243.6 MiB (`±1.43`) | 3.12 % | 138.9 |
| Paradev | Electron | 7 | 544.6 MiB (`±0.91`) | 0.51 % | 103.8 |
| Daintree | Electron | 8 | 604.2 MiB⁴ (`±3.27`) | 1.55 % | 104.1 |
| Orca | Electron | 7 | 870.9 MiB⁵ (`±6.36`) | 17.60 % | 242.2 |

² Plus a 2.2 MiB child process. ³ Plus 28.6 MiB in two child processes. ⁴ Plus 8.6 MiB child processes. ⁵ Plus 18.7 MiB child processes. ⁶ Measured separately on 21 December 2026 with the same method, over 10 rounds. OpenCode 2.6.0 replaced Electron with a native Rust app on 17 December; 2.5.1, the last Electron version, used 256.4 MiB in the 50-round suite and 254.4 MiB in this one. [OpenCode 2.6.0](https://opencode.ai/changelog/v2.6.0) Clean idle `tamok-host` measured 5.0 MiB median (1 process); the live host watching active sessions measured 25.2 MiB. [Full 50-round table, CIs and caveats](docs/M1-BENCHMARKS.md#clean-profile-desktop-footprint)

## Works With

**Sessions.** The host's conformance suite runs 16 session adapters against recorded fixtures: rosta, zmx (two wire formats, which also covers SupaCode), tmux, Zellij, WezTerm, kitty, cmux, herdr, Rex, Pi and OpenCode, plus read-only or hook-based adapters for plain terminals, Orca, Paradev and T3 Code. [Adapter list](packages/host/Tests/TamokHostTests/Conformance/ConformanceWorld.swift) · [Conformance tests](packages/host/Tests/TamokHostTests/Conformance/AdapterConformanceTests.swift)

**Agents.** Full structured adapters for Claude Code, Codex, Antigravity (`agy`, Gemini), OpenCode and Pi: status, transcripts, approvals, model switching and resume. Kimi Code (`kimi` 2.9 and later) shows status, title, model and chat, with approvals answered in the live terminal and no start or resume from Tamok. It is tested with the real Kimi 2.10.2 and a stand-in for the model ([adapter tests](packages/host/Tests/TamokHostTests/Kimi)). Another 25 coding-agent CLIs are recognized by process name, including Aider, Goose, Cline, Amp, Cursor Agent, GitHub Copilot, Kiro, Qwen Code and Amazon Q. [Agent catalog](packages/protocol/Sources/TamokProtocol/AgentCatalog.swift)

**Hosts.** `tamok-host` runs on macOS, bundled in Workspace or standalone, and on Linux (`x86_64` / `aarch64`; Ubuntu 24.04, Swift 6.2). Paired hosts can hand a session's branch, commits and uncommitted work to each other in an isolated worktree. [Linux test script](scripts/test-linux) · [Handoff tests](packages/host/Tests/TamokHostTests/SessionHandoffTests.swift)

**Automations.** A schedule you create starts a new agent in its own worktree on a fresh `auto/…` branch, with a local `pre-push` hook that blocks `main`. Merging and pushing to `main` always need a tap. [Automation guardrail tests](packages/host/Tests/TamokHostTests/AutomationsGuardrailTests.swift)

## How Tamok Fits In

Tamok takes a different trade-off from cross-platform Electron workspaces and single-tool companions: **native macOS and iPhone apps** paired with an **adapter-based host** that discovers agents running in existing terminals (`rosta`, `zmx`, `tmux`, `Zellij`, `cmux`, `herdr`, `Rex`, or plain terminals) over your own Tailscale network.

- **Trade-offs to know upfront:** Tamok Workspace is macOS 26+ only (no Linux/Windows desktop GUI; `tamok-host` runs on Linux) and the mobile companion is iPhone only (no Android app).
- **Detailed comparison:** Feature matrices, verification dates, and source citations live in [`docs/COMPARISON.md`](docs/COMPARISON.md) (corrections and updates welcome via GitHub Issues or PR).

### Terminal backend summary

| Backend | Persistent shell | Built-in splits | Restore layout after restart | OSC 7501 status | Read history without typing |
|---|:---:|:---:|:---:|:---:|:---:|
| rosta | ✅ | ✅ | ✅ | ✅ | 🟠 bounded, opt-in |
| zmx | ✅ | ❌ | ❌ | ❌ | ✅ history / tail |
| tmux | ✅ | ✅ | ❌ | 🟠 unreleased master | ✅ capture-pane |
| Zellij | ✅ | ✅ | ✅ | ✅ since 0.46.0 | ✅ dump-screen |
| Rex | ✅ | ✅ | ✅ | ✅ | ✅ capture |
| herdr-core | ✅ | ❌ | ❌ client owns layout | ✅ | ✅ read |

See [`docs/COMPARISON.md`](docs/COMPARISON.md) for the full mobile, backend, and desktop workspace notes and citations.

## Privacy and Safety

> **Your agents, your machines, your network:** Tamok may watch freely, but it only types into a session when you tap, and session data never leaves your own network unless you turn that on.

- Reading lists, transcripts, terminals, diffs and PR status is passive. Every write needs an explicit action in a client, every time. There is no auto-approve and no background typing.
- Opt-in voice Auto-Send and Hands-Free modes are off by default, use an uninterrupted cancelable countdown, hold short or destructive phrases in draft for review, and never answer permission, question or plan prompts.
- The host listens on loopback, is published with `tailscale serve`, checks the Tailscale identity against an allow-list and requires a per-device pairing token.
- Session files and terminal output are treated as untrusted input: size-capped, never executed and never logged.
- Hooks Tamok installs are additive and removable. Tamok never redirects `~/.claude` or `~/.codex` and never kills your agent processes.
- Diagnostics in Send Feedback are scrubbed and previewed before anything is sent. [Privacy policy](https://tamok.dev/privacy) · [Security notes](https://tamok.dev/docs/security) · [Push relay](docs/PUSH-RELAY.md)

## Repository Layout

| Path | What |
|---|---|
| `apps/ios/` | Tamok for iPhone and its simulator tests |
| [`apps/macos/`](apps/macos/README.md) | Tamok Workspace, local terminals and paired sessions |
| [`apps/site/`](apps/site/) | The [tamok.dev](https://tamok.dev) website and docs. Run `bun install --frozen-lockfile` and `bun run dev` here for a local preview. |
| `packages/protocol/` | `TamokProtocol`: wire types and golden JSON fixtures shared by host and apps |
| `packages/client/` | `TamokClient`: connection and observable models for the apps |
| `packages/host/` | `TamokHost` + `tamok-host` and `rosta`: adapters, status model, API and push |
| [`prototypes/keeper-m0/`](prototypes/keeper-m0/README.md) | The rosta keeper (Zig + C + `libghostty-vt`), its tests and headless benchmarks |
| `docs/` | Architecture, stack decisions, benchmarks, comparisons, CBOM and Linux notes |

## Contributing and Support

Bug reports, feature requests and questions are welcome in [GitHub Issues](https://github.com/hardmax-as/tamok/issues). For development setup, see [`CONTRIBUTING.md`](CONTRIBUTING.md): `scripts/bootstrap`, `scripts/lint`, `scripts/test`. For private or security matters, see [tamok.dev/support](https://tamok.dev/support).

## Licence, trademarks and hosted services

The source code in this repository is licensed under the Apache License 2.0 ([`LICENSE`](LICENSE)), unless a file or folder says otherwise. The fonts in `apps/ios/Tamok/Design/Fonts` are licensed under the SIL Open Font License 1.1. Third-party licence texts and notices are bundled in [`THIRD-PARTY-NOTICES.txt`](THIRD-PARTY-NOTICES.txt) and readable in-app (**Tamok Workspace → Open-Source Licenses…** on macOS and **Settings → About → Open-Source Licenses** on iPhone).

The Tamok name, logo, app icons, and product media (`apps/macos/AppIcon.icon/`, `apps/ios/Tamok/Assets.xcassets/AppIcon.appiconset/`, `docs/media/`, `docs/assets/`, `scripts/brand/`, and `apps/site/src/assets/`) are trademarks and copyrighted works of Hardmax AS and are not licensed under Apache-2.0. See [`TRADEMARK.md`](TRADEMARK.md) and the `NOTICE` files in those directories.

Hardmax AS runs two optional services: the push relay and the feedback service. They are separate, proprietary services maintained in a private repository. They are not part of this repository and are not licensed under Apache-2.0. Tamok reaches them only through documented HTTP APIs, and works without them.

Tamok is an independent project by Hardmax AS. It is not affiliated with, endorsed by or sponsored by Anthropic, OpenAI, Google or Anomaly. Claude, Claude Code, Codex, Gemini, Antigravity and OpenCode are trademarks of their owners and are named only to say which tools Tamok works with.

Tamok is named after Tamokdalen in Troms, Norway, and rosta after Rostadalen in Målselv. Built and owned by Hardmax AS.
