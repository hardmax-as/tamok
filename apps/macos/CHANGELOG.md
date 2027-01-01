# Workspace Changelog

## Unreleased

- The bundled host can keep a model and effort switch from Tamok for iPhone for the end of the agent's turn. It types the commands only when the same agent and conversation are idle with an empty input line, each confirmed before the next and audited as the phone's, and drops the switch if anything else changed, after 15 minutes, or when the phone cancels it.
- A Claude Code session whose turn has ended while background shells it started still run now counts as waiting for you, not working. Model and effort switches from the phone work again there (the bundled host refused them), **Stop** no longer sends Esc to an agent that has no turn to stop, and the phone gets its usual "done" state. The sidebar ring keeps turning while the shells run, and closing such a session from the phone still asks first.
- The phone is offered a model or effort switch only when the bundled host will accept it. Before, a newer "waiting for input" signal from Claude Code could enable **Switch** while the terminal still reported work, and the host then refused.
- A switch is refused when Claude Code's screen shows a turn in progress, as an extra check before `/model` or `/effort` is typed.
- Claude Code 2.1.358 says "Set model to … and saved as your default for new sessions"; the host now reads that as the agent's confirmation.

## 0.3.8

- Resizing a window with a rosta session, in Workspace or through `rosta attach`, no longer leaves stray letters from other lines at the start of rows. Sessions that were already running get this after they are restarted.
- A commit or push that takes long on the Mac, for example with a slow hook, no longer drops the phone's connection. The host now answers the phone's heartbeat while it runs, and requests still run one at a time, in the order they came.
- The bundled host passes `DEVELOPER_DIR` on to git, so `/usr/bin/git` no longer spends up to 40 seconds looking for Xcode on a busy Mac before the phone's Changes tab gives up. When git does fail there, the phone now says why.

## 0.3.7

- Added **Kimi Code** (`kimi` 2.9 and later): sessions in rosta, tmux, zmx, Zellij, WezTerm, kitty, cmux, Rex or a plain terminal show as Kimi with title, model, state and chat. The phone can reply and interrupt wherever Tamok can type, so not in a plain terminal. Tamok does not type while one of Kimi's prompts or panels is open; answer those in the terminal. It does not start or resume Kimi yet. Tested with Kimi 2.10.2 and a stand-in for the model, not with a Kimi account.
- When an agent in rosta reports that it needs an approval, the iPhone now says **Needs approval**. Before, it could say **Has a question**.

## 0.3.6

- Messages from the phone are typed only if the agent, conversation and shell you saw there still run in the terminal, and never into an open prompt or dialog. The bundled host checks again as it types. This needs Tamok for iPhone 1.0.8.
- Photo and file uploads from Tamok for iPhone 1.0.8 continue where they stopped after a dropped connection, instead of starting over.
- Model and effort switches from the phone are refused when the terminal's input line already has text in it, instead of sending the command as a message. This covers Claude Code and Codex. Codex sessions in cmux can no longer switch from the phone, because cmux does not show whether the line is empty; switch in the terminal there.
- When this Mac is unpaired from a host it is connected to, Workspace asks you to pair again at once. Before, an action in progress could end with "Connection problem: closed (1008: device unpaired)".
- Fixed iPhone pairing and the Njunis install getting stuck when a helper such as `tailscale` or `hdiutil` never answered or its exit went unnoticed. Both now end with an error after a time limit.

## 0.3.5

- Sessions started with the standalone `rosta new` CLI now appear as tabs under their worktree without a manual **Refresh**: Workspace scans both its own and the standalone rosta session folder (never the live folders when `TAMOK_DATA_DIR` or a keeper folder is set) and watches them with kqueue instead of polling. A keeper that refuses Workspace's attach now says so and names the `rosta attach` command instead of showing "Terminal disconnected".
- Interrupting an agent during heavy redraw no longer leaves a rosta tab on "Terminal disconnected" while the session runs on. The keeper holds a keystroke the program has no room for instead of dropping the tab's connection, and when the keeper drops a viewer that fell behind, Workspace reattaches the same tab within about a second and repaints its screen. It shows the disconnected state only when the session is gone or keeps dropping the viewer, and says so when another viewer, such as `rosta attach` in a terminal, has taken control.
- Dragging a terminal tab by its title now reorders it, moves it to another split, or tears it off into its own window. Before, only the tab's padding and icons started a drag, so plain shell tabs could not be reordered.
- The sidebar's working ring stays on while Claude Code subagents or background tasks still run after the main agent stops, and `agy` tabs keep their Gemini mark and ring after Antigravity updates itself in place.
- The **Usage Limits** bar shows the last known reading (`Last 42%`) at launch and while a probe is slow, instead of flashing `Unknown`.
- Workspace checks for updates every four hours instead of once a day. Automatic downloads stay off.

## 0.3.4

- Added **opt-in built-in Voice Dictation, Auto-Send, per-tab Hands-Free mode, and Read Aloud** under **Settings → Voice** (off by default with unassigned shortcut so macOS Dictation, Wispr Flow, Superwhisper, and Claude Code `/voice` stay untouched), featuring built-in Mac microphone pinning to keep AirPods in stereo A2DP, output-only `AVAudioRoutingArbiter` Read Aloud, sanitized bracketed paste, a cancelable countdown where any key cancels, and a hard safety firewall that never approves permission prompts or auto-submits into plain shells.
- Prevented duplicate Resume tabs by focusing an already-open live `rosta` session matching `(agent, conversationID)` and isolated idle duplicate Claude PIDs from sharing active transcript activity.
- Hardened bundled `tamok-host` Ghostty `CSI CUF` blank-cell expansion and stabilized subagent approval prompts across ticking parent turn timers and working hooks so mobile `Yes`/`No` approvals stay clickable without push flicker.
- Downscaled oversized repository logos, scanned `app/*` paths, and retried failed logo fetches across Workspace and host.

## 0.3.3

- Added **hierarchical notification rules** (`Global → Repo → Worktree → Tab`) across Workspace and bundled `tamok-host`, plus one-shot **Ping Once When Done** on any terminal tab (right-click tab, worktree, or repo row, or manage all overrides in **Settings → Notifications**).
- Hardened the bottom **Usage Limits** bar against transient refresh failures: clicking **Refresh** preserves previously known non-expired Claude and Gemini windows if a local probe times out, triggers a live refresh on the paired `tamok-host`, displays `Reset` on expired Codex windows and `Last X%` on open >1 h Gemini windows instead of `Unknown`, and throttles automatic `agy` retries when offline while keeping manual Refresh immediate.

## 0.3.2

- Cut bundled `tamok-host` idle RAM to **5.0 MiB** (**51.2 MiB** combined Mac + iPhone stack across 50 balanced rounds on Apple M5 Pro, #1 lowest of every desktop workspace tested) using a shared 2-thread SwiftNIO event loop, `MallocSpaceEfficient` (stripped from child shells), and startup page reclamation.
- Added **Tamok Workspace → Open-Source Licenses…** (also in Settings → General): a searchable window with the full licence and notice texts of every bundled component, shipped as `Contents/Resources/THIRD-PARTY-NOTICES.txt`.
- Made crash reporting opt-in: Workspace sends nothing until you turn on **Settings → Crash reports**, and the bundled `tamok-host` reports only with `"crashReportingEnabled": true` in its `config.json`.
- Replaced bundled OpenCode agent icons with Tamok's own original mark and standardized bundled terminal backend naming to lowercase **rosta** across Workspace, `tamok-host`, and docs.
- Fixed Linux host compilation (`CryptoKit`/`Crypto` guard and Glibc `RLIMIT_NOFILE`) so `tamok-host` builds and passes all 1,392 Linux tests cleanly.

## 0.3.1

- Cut idle **Tamok Workspace** RAM to a 5-round median of **49.0 MiB** (down from ~65.7 MiB, #1 lowest across 8 coding-agent desktop apps at 0.02% idle CPU and 0.5 wakeups/s) via `MallocSpaceEfficient` (stripped from child shells), one-shot post-startup page reclamation, lazy agent-mark loading, and compact static glass textures — with zero features or visual fidelity removed.
- Updated bundled `tamok-host` to parse modern Claude Code rule-framed and fork-agent permission prompts with full evidence, support live-terminal mobile approvals with TOCTOU verification and paged `approvalEvidence` on rosta sessions, and coalesce concurrent rosta `screen()` reads so multi-line and photo-attachment messages sent from iPhone never drop Enter (`\r`) while live terminal streaming is active.
- Fixed Xcode 27.3 type-checker compatibility in `WorkspaceUsageBar`.

## 0.3.0

- Added native macOS desktop notifications (`Needs you`, `Done`, `Failed`), live Dock badge for pending approvals, per-event alert sounds, per-tab and per-worktree **Mute** and **Mark Unread**, optional **Hoist Needs-You Worktrees** in the sidebar, and silent APNs auto-clear when approvals are answered on Mac.
- Added an actionable **Pull Request & CI Inspector** (Merge PR with strategy picker and `--match-head-commit` safety, Mark Ready for Review, Close PR, Copy Failed CI Logs, Send Failed Logs to Agent, and Re-run Failed CI Jobs) and upgraded the **Changes / Diff** viewer with 11-language syntax highlighting, Unified and Side-by-Side Split modes, in-diff Find (`⌘F`), hunk navigation, per-file Viewed tracking, per-file Stage / Unstage / Discard, and inline diff comments.
- Added APFS copy-on-write (`clonefile`) worktree creation, SHA-256 trust-gated `tamok.json` `setup` / `run` (`⌘R` / `⌘.`) and named scripts, **Undo Close Tab** (`⇧⌘T` within 60 seconds), **Close Other Tabs** / **Close Tabs to the Right**, **Jump to Next Needs-You** (`⌥⌘J`), **Open in Editor** (`⌘O`), `⌃1`–`⌃0` sidebar switching, auto-open first terminal in new worktrees (with opt-out toggle), Command Palette recency / `#123` PR / `path:line` jumping, reversible worktree archiving and pinning, and opt-in local branch deletion.
- Eliminated terminal tab-switch lag and sidebar header hover lag, made the sidebar search field cleanly collapsible via the magnifying-glass button (`⇧⌘L`), resolved unvisited background tab titles on launch, and fixed the sidebar's pulsing green working ring for Gemini (`agy`) tabs across worktree and repository rows.
- Fixed bundled `tamok-host` Rex CLI flags, OpenCode V2 endpoints, unintended SupaCode auto-relaunches, expanded the worktree right-click menu, passed `TAMOK_WORKTREE_PATH` and `TAMOK_ROOT_PATH` into rosta shells, standardized bundled terminal backend naming to **rosta**, and routed Sparkle update checks through an aggregate-only redirect counter (`tamok-notify.hardmax.no/v1/appcast.xml`).
- Enabled starting new coding agents directly in **Tamok Workspace (rosta)** from iPhone (defaulting ahead of SupaCode and surfacing as live Workspace tabs automatically), fixed >1,024-byte multi-line prompt truncation and first-prompt launch races across rosta and `zmx` with paced 512-byte PTY chunking and scaled paste-settle delays, and fixed Stop / Interrupt on auto-discovered rosta sessions.

## 0.2.15

- Added live terminal and reader text-size zoom (`⌘+` / `⌘=`, `⌘−`, `⌘0`, plus numeric keypad variants and **View** menu items) across local terminals (recalculating grid dimensions and resizing the PTY), remote paired terminals, detached windows, and read-only agent readers, alongside a **Terminal Text Size** control in Settings.
- Added an in-terminal **Find Bar** (`⌘F`, `⌘G`, `⇧⌘G`, `⌘E` under **Edit**) with live match counter, case-sensitive / regex / whole-word toggles, non-detaching focus on remote paired terminals, and automatic focus return on Escape or close.
- Added a **Terminal** menu with **Clear Scrollback** (`⌘K`), **Reset Terminal** (`⌥⌘R`, also in the right-click menu), OSC 133 **Previous/Next Prompt** navigation (`⌘↑` / `⌘↓` with line-scroll fallback), **Scroll to Top / Bottom** (`⌘Home` / `⌘End`), and `Shift+PageUp/PageDown/Home/End` scrollback shortcuts.
- Added a **Command Palette / Quick Switcher** (`⌘P` / `⇧⌘P`) with fuzzy search across open tabs, repositories/worktrees, and Workspace commands.
- Fixed the duplicate `⌘⌥F` shortcut conflict (keeping **Files Inspector** on `⌘⌥F` and moving **Find in Sidebar** to `⇧⌘L`), added **Focus Previous Split** (`⌥⌘[`), `⇧⌘[` / `⇧⌘]` tab switching aliases, **Rename Tab…** (`⇧⌘I`), **Message Agents…** (`⇧⌘B`), and **Select All** (`⌘A`) on remote paired terminals.
- Added a dedicated **Settings → Terminal** tab with installed monospace font-family selection, cursor shape (**Block / Bar / Underline**) and blink toggle, **Option as Meta** (`Off`, `Left Option`, `Right Option`, `Both` — preserving international keyboard characters on Right Option), configurable live scrollback limit (`2,000`–`100,000` lines), opt-in **Copy on Select**, **Trim Trailing Whitespace on Copy**, and opt-in trackpad **Pinch to Zoom**.
- Updated bundled `tamok-host` so remotely closing managed rosta terminals started before an in-place app update verifies unlinked `tamok-keeper` processes cleanly.

## 0.2.14

- Normalized distributed `.dmg` bundle, `_CodeSignature`, and volume-root permissions (`0755`/`0644`) under strict builder umasks and checked existing host conflicts on `.notFound` in **Local Host Setup**, resolving false "macOS cannot find the bundled service" errors when enabling the bundled host.
- Fixed bundled `SMAppService` `tamok-host` agents reporting `canRestart = false` so settings that require a restart can be restarted directly from iPhone, prevented uninstalled DMG previews from restarting the installed `/Applications` host daemon, and gated **Local Host Setup** Keep Awake and Automations controls when the bundled host is not running.
- Fixed status-bar **Keep Awake** holding a real local power assertion whenever no live local `tamok-host` is connected, separated the **Status Bar** reset button from opt-in **Memory Usage Badges**, wired **Settings → Appearance → Reset to Default** to also reset toolbar toggles (with per-defaults isolation), synced **Default Editor** live across Settings and Files Inspector, and fixed **GitHub Lookups** precedence so remote iPhone changes and local toggles never snap back.
- Added opt-in live RAM usage badges for repositories, worktrees, folders, and terminal tabs (**Settings → General → Memory Usage Badges** and the **Resources** popover, default off, zero extra polling).
- Fixed pasting copied Finder files and clipboard screenshots (`⌘V` and context-menu Paste) into local terminals so files paste as shell-escaped full paths and clipboard bitmaps save privately and paste as attachment paths instead of bare filenames.
- Replaced the scroll-morphing sidebar header with a permanent compact Repositories/Inbox icon bar with hover labels (eliminating scroll jitter), and preserved conversation titles on unvisited background terminal tabs across Workspace restarts and updates.

## 0.2.13

- Synced local rosta tab renames with `tamok-host` so custom terminal titles stay in sync across paired devices and can be renamed remotely from iPhone.
- Updated bundled `tamok-host` with remote close for managed rosta terminals (guarded by explicit confirmation and active-work checks), on-demand remote Git worktree storage inspection and safe cleanup from mobile, and preserved spacing for Ghostty CSI cursor-forward sequences in iPhone live terminal cards.

## 0.2.12

- Standardized Workspace formatting to English (`en_US`) across dates, relative timestamps, percentages, line counts, and worktree byte sizes so English labels never mix system-locale separators or month names.
- Synced AppKit window and application appearance when an explicit Light, Dark, or Tamokdalen backdrop is selected (plus explicit popover color schemes), ensuring status-bar popovers match Light mode even when macOS runs in Dark mode.
- Made **Settings → Appearance** and **Settings → General** cleanly scrollable with a pinned **Reset to Default** footer that fits on 14-inch screens, aligned accent tints across Onboarding and Settings, shortened the onboarding primary button to prevent truncation, and wrapped full Tailscale pairing instructions and URLs in **Local Host Setup**.
- Polished sidebar, status bar, and sheet details: hid redundant slash-to-dash worktree folder subtitles (`feat/cache` / `feat-cache`), showed a clear paired-Mac empty state in Inbox mode, stabilized toolbar item sizing, strengthened Light mode's **Subtle Step** sidebar contrast, removed literal backticks and lowercase agent IDs in Automations and New Agent, unified **Gemini (Antigravity)** naming, gave **Keep Awake → Off** a neutral selected style, labeled remote listening ports with their host name instead of `localhost`, removed duplicate status text in the Njunis card, and compacted Broadcast recipient rows.
- Made the sidebar **Filter** button compact (icon-only until hovered or active) with an automatic edge fade on overflowing status chips so horizontal scrolling is easier to spot and more chips fit side by side.
- Made **Sign in in Terminal** (`gh auth login`) the primary action when GitHub CLI is not signed in, added clickable GitHub `@username` contributor support to **What’s new** and Sparkle release notes, raised local terminal scrollback from 2,000 to 10,000 lines with automatic scroll-to-bottom on typing, and updated bundled `tamok-host` so idle rosta shells report as `Shell` / `Idle` with their folder name instead of raw `r-*` / `terminal` / `Unknown` rows and wide (>160-column) rosta terminal history pages decode cleanly.

## 0.2.11

- Fixed `⌘W` closing the entire Tamok Workspace window instead of only the active terminal tab on macOS 26 (moving Close Tab / Close Window out of the silently omitted `.saveItem` group into `.newItem` so `⌘W` always targets Close Tab and strips `⌘W` from system Close).
- Raised the minimum tab strip width from 96 pt to 168 pt so terminal tab titles remain readable (12–15 characters alongside status and agent badges) before scrolling horizontally, and auto-scroll the active tab into view on open and switch.
- Preserved active terminal text selections across dynamic in-place TUI redraws (such as agent `loading…` spinners), preventing highlight flicker during drags and sudden deselection on mouse release while still clearing normally on clicks, alternate-screen transitions, resizes, and resets.
- Fixed bundled `tamok-host` silently dropping all rosta keeper watches when more than 16 rosta sessions were active (raising the endpoint cap to 256, keeping bounded watches on overflow, and raising `RLIMIT_NOFILE` on startup so iPhone cards retain full context, live status, and CPU/RAM).

## 0.2.10

- Harmonized the Hairline Flat bottom status bar with the translucent Liquid Glass sidebar across Tamokdalen, Dark, and Light backdrops so the bottom-left corner transitions seamlessly without a color or opacity cliff.
- Replaced 120 Hz SwiftUI `.repeatForever` animations on working agent icons with a 12 Hz out-of-process CoreAnimation opacity halo (`PulsingAuroraRing`) that pauses completely when inactive, occluded, or under Reduce Motion — cutting main-thread wakeups while agents work from ~120/s to near zero and dramatically lowering WindowServer GPU/CPU load.
- Fixed bundled `tamok-host` duplicating `Tamok Workspace.app` rosta sessions as read-only `terminal` cards on iPhone (and blocking native hook/permission routing) by parsing macOS `.app` executable paths containing spaces and reconciling read-only fallback rows against live multiplexers.

## 0.2.9

- Unified the macOS 26 topbar surface across the entire detail and inspector width (eliminating the vertical seam behind toolbar glass capsules), split Repo Stats, Quick Agents, Open In, and Inspector toggles into distinct Liquid Glass capsules via `ToolbarSpacer(.fixed)`, and made the right-side inspector remember one shared width when switching across Files, Changes, and Pull Request.
- Enabled one-click **Send Feedback** out of the box (posting only your message and opt-in scrubbed diagnostics directly to Hardmax's feedback relay without opening Mail/Safari).

## 0.2.8

- Made the right-side **Changes / Diff**, **Files**, and **Pull Request** inspector sidebar smoothly drag-resizable along its left divider (with `resizeLeftRight` cursor, subtle hover/drag highlight, dynamic clamping so the terminal stays readable when resizing the window, per-panel persisted widths across restarts, and double-click to reset to default width).

## 0.2.7

- Added an optional, skippable **Njunis** integration step to First-Run Onboarding (*"Do you bill agent time to clients?"*) and a dedicated **Integrations** tab in **Settings (`⌘,`)** with verified one-tap installation (`releases.njunis.app/latest.json` SHA-256, Apple Developer ID `QS22KUQ4QT`, and notarization check via `tamok-host`), direct `njunis://setup-capture` launch, and live loopback `/healthz` capture status polling.

## 0.2.6

- Fixed popup menus opening away from their trigger buttons on macOS 26 by anchoring all custom non-toolbar menus through a shared native AppKit `NSMenu` presenter (`AnchoredMenuButton`): the sidebar worktree filter pill (`Filter` / `Working`), the scroll-collapsed header filter icon, the `⋯` actions menu on repository and folder rows (which now also stays visible while its menu is open), the split tab-bar chevron menu, the Repo Activity popover options menu, and the `From ~/.ssh/config` host picker in the Add SSH Repo sheet.

## 0.2.5

- Added **tear-off terminal windows**: drag any local or paired tab out of Workspace (or use **Move to New Window**, `⇧⌘M`) to pop it into its own lightweight native window without reconnecting the live terminal; closing the detached window docks the tab right back into its home folder, and detached tabs are preserved across quits and updates.
- Added a dedicated **Tamokdalen** fjord-night gradient and subtle aurora hairline to the Hairline Flat bottom status bar so it remains visually distinct from neutral Dark mode, plus a **`System`** backdrop option in **Settings → Appearance** and First-Run Onboarding that automatically follows macOS Light/Dark switching (with a configurable **System Dark Style**: **Tamokdalen** [default] or **Dark**).
- Expanded rosta wide PTY support up to **500 × 200** across `tamok-keeper`, `rosta-attach`, and `LocalRostaTransport` (with automatic fallback for older keepers) and fixed signal-mask inheritance in `rosta-attach` so terminal resizes and signals are never dropped.
- Populated the macOS **Help** menu with direct links to `tamok.dev/docs`, Keyboard Shortcuts, Support, What's New, and Feedback, and cleaned up the **CLI Tools & Updates** popover (hiding uninstalled legacy `zmx`, collapsing optional CLIs, and showing the bundled rosta version clearly).
- Hardened Git push branch protection in Changes, automation `pre-push` hooks and PR fork/author filters, screen-only approval refusal checks, crash-report secret scrubbing, and 1-click **Publish on Tailscale & Show QR** onboarding text.

## 0.2.4

- Updated the Tamok app icon to **Aurora Crest (D4)**: a larger, Dock-legible `>_` prompt in the polar night sky backed by a focused aurora glow, classic two-band northern lights, and two-layer Tamokdalen valley silhouettes across macOS Liquid Glass, iPhone, and `tamok.dev`.
- Redesigned the bottom status bar to **Hairline Flat (B1)** — a sleek 26 pt flat matte bar with a 1 px hairline top divider, borderless hover buttons, subtle vertical dividers, and color reserved for warning/critical quotas (`>= 75%` / `>= 90%`) and live indicators — with a **Style** toggle (`Hairline Flat` / `Frosted Pills`) in Settings and the bar's right-click menu.
- Replaced bright system-blue sidebar folders with a custom **Aurora** (`M4`) two-tone vector folder silhouette harmonized with Polar Night and Dawn, plus a **Sidebar Folders** style picker (`Aurora`, `Slate`, `Monochrome`) in **Settings → Appearance**.
- Enabled **OSC 8 hyperlinks** and implicit URL **`⌘+Click`** link opening (validated `https`/`http`/`mailto` only), added a native macOS **right-click context menu** in terminals (Open Link, Copy Link, Copy, Paste, Select All, Clear Scrollback, Split Right, Split Down) while preserving SGR mouse reporting, allowed sanitized **OSC 0/2** tab titles for interactive non-agent commands, inherited live **OSC 7** working directories when splitting terminals, and added a **Default Editor** picker in **Settings → General** and the **Open In** menu.
- Added gentle **pulsing working indicators** (aurora halo respecting Reduce Motion) and warm amber waiting rings directly on agent icons in the sidebar and terminal tabs, plus distinct **`Working`** and **`Idle`** filters in the sidebar filter bar.
- Merged live loopback `tamok-host` `/plan-usage` directly into Workspace so live Claude, Codex, and Gemini quotas match the iPhone app immediately, and prevented slow CLI teardown from truncating `agy` quota reads.

## 0.2.3

- Added an explicit **Commit, Push & Open PR** box docked inside the Changes inspector (`WorktreeGitActionsView`), supporting Stage all, commit messages (preserving repository hooks, never `--no-verify`), non-force push with ahead-count badges and confirmation on `main`/`master`, and a Draft/Ready Pull Request creation sheet via `gh pr create`.
- Added **Direct SSH Worktrees** in the sidebar (`SSHWorktreesSidebarSection`), discovering remote Git worktrees read-only over `/usr/bin/ssh` and `~/.ssh/config` (zero stored credentials) and launching interactive `ssh -t` tabs inside local rosta sessions on click.
- Fixed Gemini & Claude usage pills in the bottom status bar and host (`LocalCommand.read` now waits for slow CLI MCP teardown after stdout EOF, `GeminiUsageReader` default timeout raised to 25 s, and `.reset`/`.unknown` providers such as Claude after weekly reset remain visible alongside numeric quotas).
- Removed the opaque gray AppKit focus rectangle inside the minimalist sidebar search capsule by using a borderless transparent `NSTextField` with `focusRingType = .none`.
- Streamlined 1-click iPhone QR pairing: Local Host Setup now checks the Tailscale route automatically on open, auto-mints the QR code immediately after one-click Tailscale publish, exposes Tailscale install/open/HTTPS-admin helper buttons, and adds **Pair iPhone (QR)…** directly in menus and first-run onboarding.
- Fixed paired iPhone messaging and approvals on Tamok Workspace rosta sessions and long-running prompts: `tamok-host` now observes companion macOS rosta directories automatically, enables signed rosta `managedSend` + `rawKeys` with verified `rawInput` fallback while Workspace holds the local tab, raises default `PermissionRequest` hook hold timeouts to 540 s (560 s installer), recognizes Claude Code's `Ask · <header>` and `Type something else` prompt layout, and allows single-use explicit mobile answers on verified, unclipped prompts with live pre-write screen re-verification.

## 0.2.2

- Fixed `Shift+Enter` (`Shift+Return` / `Shift+KeypadEnter`) inserting a newline inside coding agents across Kitty keyboard protocol (`CSI 13;2u`), xterm `modifyOtherKeys` (`CSI 27;2;13~`), and legacy/reattached rosta, `zmx`, and paired sessions (`LF`).
- Added a minimalist sidebar search bar (`⌥⌘F` and compact header magnifying-glass button) that filters repositories, folders, worktrees, open tabs (with direct jump on click), paired sessions, and on-disk past sessions across Claude Code, Codex, Antigravity (`agy`), OpenCode, and Pi with 1-click resume.
- Added **Update All** and **Install Missing** bulk actions (plus Copy Batch) in the status-bar **CLIs** popover so installed tools can be updated or missing agent CLIs installed sequentially in a single visible terminal tab.
- Fixed live coding-agent icons not showing on repositories, worktrees, collapsed branch groups, `/usr/bin/login`-wrapped `zmx` tabs, and unvisited background tabs — showing active provider icons immediately beside repo headers, worktree rows, and folders.
- Improved terminal blue and yellow vibrancy over translucent Tamokdalen and Dark Liquid Glass using gamma-corrected linear Metal text blending, richer dark-glass scrim balance, and higher-chroma WCAG AA ANSI palettes.
- Removed automatic `zmx` fallback when starting new local terminals in Workspace now that rosta ships bundled inside the app, while keeping existing `zmx` sessions discoverable and attachable.

## 0.2.1

- Eliminated sidebar scroll jitter by keeping the `.safeAreaBar` header at a fixed height (`38 pt`) during scroll-collapse crossfades, isolating scroll-collapse state out of root `WorkspaceView`, widening collapse/expand hysteresis (`44 pt` / `12 pt`), and coalescing sidebar/titlebar/window-surface AppKit observer updates.

## 0.2.0

- Shipped Universal2 (Apple Silicon `arm64` + Intel `x86_64`) binaries for Tamok Workspace, `tamok-host`, `tamok-keeper`, `rosta-attach`, and Sparkle so both Apple Silicon and Intel Macs are natively supported.
- Added interactive OpenCode 2.x control (send prompts, Ctrl-C/Escape interrupts, TOCTOU-verified permission approvals, and `--session` conversation resume) alongside first-class Pi 1.10.0 support.
- Added 1-click Tailscale Serve publishing and in-app scannable QR-code pairing directly inside Local Host Setup, eliminating required Terminal commands for iPhone setup.
- Added a unified **Resume Conversation…** browser (`⇧⌘R` and **New Agent → Resume Previous…**) across Claude Code, Codex, Antigravity (`agy`), OpenCode, and Pi.
- Expanded coding-agent recognition to 30 CLIs across host, iPhone, and Workspace, added `llama.cpp` (`127.0.0.1:8081`) local server discovery alongside Ollama, LM Studio, and MLX LM, and added a 1-click **Run** launcher in Local Models.
- Added a per-provider Multi-Account Switcher with live per-account quota previews in the Usage Limits popover and New Agent sheet (`CLAUDE_CONFIG_DIR`, `CODEX_HOME`, `GEMINI_CLI_HOME`) strictly scoped to newly launched terminals.
- Added rosta CLI pane splits (`rosta split`) and persistent restart-surviving layouts (`rosta layout save|restore|ls|show|rm`).
- Added Finder file and image drag-and-drop onto local terminals, including unfocused/idle windows.

## 0.1.14

- Moved the `tamok_` wordmark into the sidebar titlebar beside the traffic lights (clicking it scrolls the sidebar back to the top), and added smooth scroll-collapsing for the sidebar browse picker and filter controls into a minimalist icon bar while scrolling down.
- Moved **Message Agents** into a customizable native toolbar button and compacted the empty **Remote Macs** sidebar footer to reclaim vertical sidebar space.
- Aligned all top-bar Liquid Glass capsules (Repo Stats, Quick Agent Launchers, Open In, and Inspector toggles) to uniform height with generous horizontal edge padding, and added smooth hover highlights across all top-bar and bottom status-bar buttons.
- Matched the Repo Activity popover segmented tab order (`Open Issues`, `Open PRs`, `Commits`) left-to-right with the top-bar buttons and widened the commit short-SHA column so 8-character hashes never wrap.
- Removed the niche SupaCode session import entry from the public File menu while keeping already-attached sessions and **Continue in New Terminal…** working seamlessly.

## 0.1.13

- Interleaved worktree branch-prefix groups (`chore`, `feat`, `fix`, `perf`, etc.) alphabetically alongside ungrouped checkouts directly below the default checkout, keeping collapsible prefix sections immediately visible in long repository lists.
- Made top-level repositories and folders draggable directly from their title text and icon with a compact header preview, and added smooth 60 Hz edge auto-scrolling when dragging near the top or bottom of a long sidebar list.
- Extended **Continue in New Terminal…** to support Antigravity (`agy --resume`) alongside Claude Code and Codex, allow continuing conversations whose folder is in a sibling worktree, and expose **Continue in New Terminal…** directly in the tab right-click menu for moving imported SupaCode sessions onto rosta.
- Fixed Metal terminal drawable restoration and PTY resize sync (`HiddenDrawables.restore`, `LocalTerminalTitle.onSizeChanged`, `LocalTerminal.viewDidMoveToWindow`/`layout`) so switching tabs or toggling between split-screen and full-screen never squishes text or leaves columns stuck narrow until the next keypress.
- Improved local Usage Limits refresh (`LocalUsageMetricsStore`) so fast Claude and Codex readings appear immediately without waiting on `agy usage --json`, Gemini probes use a 20 s timeout, and transient empty Gemini responses never poison the 5-minute cache.

## 0.1.12

- Fixed **File → Open SupaCode Sessions…** to resolve SupaCode's zmx session ID from `tab.content.id` (falling back to `tab.id`), recovering live split, moved, and reopened SupaCode tabs whose content UUID differs from their tab UUID.
- Updated SupaCode session import to remember any missing or previously hidden folders in the sidebar, populate each folder's tab bar cleanly in one pass without triggering an attach storm or back-history spam, and keep the user's current folder focused when it receives imported tabs.

## 0.1.11

- Added direct in-process Unix-socket attachment (`LocalRostaTransport`) for rosta terminals in Workspace, removing the per-tab `tamok-host rosta attach` subprocess and extra PTY so 16 idle rosta tabs use 16 helper processes instead of 32 and cut helper RAM by over 70 %.
- Moved `tamok-keeper` peer signature checks into a short-lived forked copy while single-threaded so long-lived keepers never retain `Security`/`CoreFoundation` pages (`2.11` to `1.16 MiB` per keeper), and extended interactive `'L'`/`'F'` peer checks (`verified_terminal_peer`) to accept signed `com.hardmax.tamok.workspace` and `com.hardmax.tamok-rosta` under the exact same team and hardened-runtime rules.
- Bundled a minimal native `rosta-attach` (~50 KB) CLI helper handed off via `execv` by `rosta attach`, cutting standalone CLI attach footprint from `4.06` to `2.42 MiB`.
- Fixed hidden warm Metal terminal drawable reclamation (`HiddenDrawables`) so delayed layout or output never leaves full-size drawables retained on background tabs, and tightened deferred drawable release to 2 seconds.

## 0.1.10

- Added verified local macOS app icon loading for Claude, Codex, Gemini, and Antigravity (`LocalInstalledAgentMarks`) across Quick Agent Launchers, bottom status bar pills, Usage Limits and Resource popovers, worktree rows, terminal tabs, and appearance settings.
- Fixed Light-mode `Filter` button legibility in the sidebar filter bar (`>= 4.5:1` WCAG contrast verified against rendered Light and Dark AppKit frames).
- Swapped live local terminals inside a persistent AppKit container (`LocalTerminalContainerView`) without rebuilding the SwiftUI host view on tab switch, deferred warm hidden Metal drawable release by 5 seconds to avoid reallocation during rapid tab switching while keeping idle memory low, moved foreground process validation off the synchronous switch frame, and tightened rosta socket startup polling to 2 ms.
- Added rosta support to `apps/macos/Benchmarks/bench` so Workspace can be benchmarked directly on its default rosta backend alongside `zmx`.

## 0.1.9

- Moved the bottom status bar cleanly below the sidebar and detail split so it never overlaps Remote Macs, and matched its surface and translucency to the selected Tamok backdrop and Liquid Glass style.
- Fixed local Usage Limits so Gemini (Antigravity `agy`) no longer times out, Claude surfaces stale-but-open windows and standard keys alongside `limits[]`, and all observed providers stay visible in the popover.
- Added read-only native IOKit detection for external Keep Awake assertions (`caffeinate`, Amphetamine, etc.) on the coffee-cup pill and popover without spawning subprocesses.
- Streamlined the CLI Tools popover to a single primary Install/Update button plus a compact copy icon, fixed native Claude Code updates (`claude update`), and prevented footer text truncation.
- Removed the duplicate Liquid Glass capsule and commit-count clipping on the top-bar Repo Stats pill, fixed Quick Agent Launchers discovery so installed agent buttons appear reliably, and added a direct local Turn On GitHub Lookups (`gh`) toggle without requiring Local Host Setup.
- Added live foreground agent icon and tab title detection for rosta terminals across terminal tabs, worktree rows, and collapsed repositories, and fixed `proc_listchildpids` child-count handling in rosta discovery.

## 0.1.8

- Added a customizable Liquid Glass bottom status bar with local and paired usage limits (Claude, Codex, Gemini) and detailed quota popovers, Keep Awake toggle, Resources and Worktree Cleanup popover, detected listening dev-server ports, and on-demand local CLI version and update tools.
- Added customizable top-bar Repo Stats (Issues, PRs, and local Commits with activity popover), one-click Quick Agent Launchers for installed agents in the focused worktree, and a sidebar PR and status filter bar (All, Active, Needs you, Open PR, Failing CI, Merged).
- Expanded rosta CLI to full `zmx` command parity (`new`, `attach`, `send`, `run`, `wait`, `tail`, `print`, `write`, `detach`, `kill`, `history --screen/--scrollback/--vt/--html`, `ls --short/--json`, labels, `print-env`, and shell completions) and automatic discovery of externally started rosta sessions in Workspace.

## 0.1.7

- Made rosta the default terminal backend for new Workspace terminals (with bundled signed `tamok-keeper`, automatic host discovery, automatic `zmx` fallback when rosta is unavailable, and a backend picker in Settings).
- Added a built-in Changes / Diff inspector (Working Tree and Branch scopes, unified syntax-styled diff across Tamokdalen, Dark, and Light themes, inline diff line comments into the shared review tray, and quick View Diff navigation from Files).
- Switched Worktree Storage & Cleanup to progressive streaming so worktrees appear immediately while disk usage and Git status measure concurrently in the background.
- Reduced multi-tab Workspace memory footprint by releasing warm hidden terminal Metal drawables while keeping sessions responsive.
- Updated support feedback links to direct email support.

## 0.1.6

- Added explicit cross-host session handoff to transfer a branch, unpushed commits, uncommitted changes, untracked files, and an optional prompt note to another paired Tamok host into an isolated `handoff/` worktree.
- Eliminated per-keystroke stalls on the Workspace-to-rosta interactive terminal path with zero-thread kqueue status polling, event-driven socket readability wakeups, direct open-grant input checks, and single-hop wake delivery.
- Added live model and reasoning-effort switching for Claude Code and Antigravity (`agy`) alongside Codex when a writable session is ready, and fixed Antigravity transcript unwrapping and outbox reconciliation on paired devices.

## 0.1.5

- Prevented the sidebar worktree selection bar from overlapping the pull-request/branch icon and added drag-and-drop reordering for pinned folders and repositories.
- Gated workspace keyboard shortcuts while modal sheets are open, hardened active port-forward and automation sheets, and suspended occluded terminal title polling until the window is visible again.
- Upgraded Session Search empty states and Session Search Settings to a native NavigationStack and grouped Form layout.
- Added read-only Paradev and T3 Code session adapters, filtered internal agent and OS ephemeral ports out of dev-server port chips, and hardened host port-forwarding allowlists, automation audit logging, SSH tunnel flags, and shared crash scrubbing.

## 0.1.4

- Clicking repository, branch-prefix, and group titles in the sidebar now toggles expand and collapse across the full row width.
- Fixed Light mode contrast for selected sidebar rows, tab highlights under Reduce Transparency, Default/needs-you amber badges, and unseen activity dots, plus Escape dismissal in Repository Settings and hover hit-testing on hidden row actions.
- Hardened worktree ignored/untracked file copying with hop-by-hop no-symlink checks, strict git fetch protocol/environment allowlisting, bounded terminal teardown, and full Linux host portability with OrbStack verification.
- Added the RexSource adapter for Superlogical Rex sessions with recipient-verified writes and OSC 7501 status support.

## 0.1.3

- Added dynamic terminal contrast (WCAG AA default with Off, Auto, and High presets in Appearance), curated 16-color ANSI palettes for Tamokdalen, Dark, and Light backdrops, and live OSC 10/11 and COLORFGBG theme syncing across local and remote terminals.
- Added sidebar repository and folder hover controls (more-actions menu, quick + for New Worktree or New Tab, and disclosure chevrons), non-destructive Remove from Workspace confirmation, per-repository Customize Appearance (custom title and tint), Repository Settings (global and per-repository base branch, ignored/untracked file copying, default worktree directory, Git Forge opt-out, merge strategy, non-destructive post-merge option, and copyable TAMOK_WORKTREE_PATH and TAMOK_ROOT_PATH environment variables), and an upgraded New Worktree sheet with searchable base refs and optional remote fetch.
- Added listening dev-server port detection with explicit click-to-tunnel forwarding, nested parent/child session trees in the sidebar, and privacy-first optional crash reporting with strict local scrubbing and a Settings opt-out toggle.
- Upgraded the bundled host with rosta immediate ready snapshots and newest-first scrollback, local-first scheduled automations and PR/CI watchers with quota guard, SSH tunnel transport, and structured CLI events.

## 0.1.2

- Redesigned Workspace Liquid Glass chrome with three selectable backdrops (Tamokdalen default, Dark, Light), five Liquid Glass styles (Subtle Step default, Monolith Glass, Aurora Veil, Aurora Crown, Reeded Aurora Glass), static zero-fps cached textures, and appearance pickers in Settings and first-run onboarding.
- Added always-visible lowercase tamok_ wordmark in the sidebar (paused when inactive or under Reduce Motion), Command-held ⌘1–⌘9 tab shortcut hints, single-capsule Files/PR toolbar controls, and removed Mirror mode and the redundant Local Terminals bottom list.
- Added live terminal tab auto-renaming and agent marks for Gemini (agy), OpenCode, Claude, and Codex across tabs, folders, worktrees, and collapsed repositories, vertically centered branch/PR icons, redesigned Message Agents broadcast controls, and always-actionable Turn On GitHub Lookups controls in the PR Inspector.
- Hardened bundled host session discovery against transient scan timeouts and added Gemini (agy) queued-message detection with confirmed Send now (Alt+M) delivery.

## 0.1.1

- Added a collapsible right-side inspector with Pull Request Inspector (⌘⌥P, opt-in) showing PR details, author, commit and diff counts, check status summary, and browser links, plus Files Inspector (⌘⌥F) showing the worktree file tree with git status badges (A, M, D), dimmed ignored files, and read-only file previews.
- Added drag-and-drop terminal tab reordering within a split and across splits while keeping running terminal sessions connected and updating ⌘1–⌘9 shortcuts and saved layout automatically.
- Added Google Antigravity (agy) / Gemini CLI support in the bundled host and Workspace status bar, including live session status, steering, and 5-hour and weekly plan quota readings.
- Improved reliability for bundled host session routing, verified chat delivery, and local status updates.

## 0.1.0

- First release for testers. Workspace carries the host the Tamok iPhone app connects to. Local Host Setup turns it on, checks Tailscale and shows the commands that pair your iPhone.
- Workspace shows the version of an available update while you work. Choose View Update to read the release notes and install it.
- In Settings, choose whether Workspace checks for updates and downloads them automatically.
