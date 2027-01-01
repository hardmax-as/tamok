# iPhone Changelog

## Unreleased

- **Model and effort** is now one page: pick a model, an effort or both, and one tap switches what changed, model first. The page shows what is current, what you picked and what will change, says when the agent has not reported its effort yet instead of "CLI default", and marks the alias of the running model (for example **sonnet** for claude-sonnet-5-5) as current.
- When a Claude Code or Codex agent is busy, **Switch when this turn ends** asks the Mac to switch once the turn is over, even if the phone is asleep. It types only into the same agent and conversation with an empty input line, and drops the switch if anything else changed, after 15 minutes, or when you cancel. The model chip shows "opus · xhigh after this turn" meanwhile, and the sheet shows how it ended. Codex also keeps **Interrupt and switch…**. This needs an updated Mac host; with an older one the page says to wait, as before.
- The sheet no longer sends a switch the Mac would refuse: it follows the host's readiness, and for Claude Code it says that the choice also becomes the default for new sessions.
- With an updated Mac host, a Claude Code session whose turn has ended while background shells still run shows as waiting for you instead of working, so you can reply and switch model or effort without **Stop**.

## 1.0.9

- **Kimi Code** sessions now have their own name and icon. With an updated Mac host they also show title, model, state and chat, and you can reply and interrupt. Tamok does not type while one of Kimi's prompts or panels is open.
- Added a quiet line in the inbox when a newer Tamok has been on the App Store for a day, with **Update** and a close button that hides it for that version. When an old version is no longer safe or no longer works with the Mac, the app says so where you would write: sending, approving and starting agents wait for the update, while reading and **Stop** keep working. **Settings → About → Check for updates** (on by default) turns off the daily check with Apple and tamok.dev, which sends nothing about you, your sessions or your machines.
- When git fails on the Mac, the Changes tab now says why, for example that git took too long. Before, it said the host could not deliver something to the terminal.
- A commit or push that takes long on the Mac no longer shows an error while it is still running: the tab's background refresh waits behind it and timed out. Starting a commit or push also clears an older error.
- The Changes tab now waits as long as git may take on a busy Mac, instead of saying after 10 seconds that the host did not confirm in time.
- A long reply in the live card now shows its newest six lines, with "…" in front. Before, it showed the first lines and the end of the last sentence, with the middle missing.

## 1.0.8

- Added a delivery status to every message you send. **Delivered** shows with a quiet check mark, and when an answer is lost on a bad network the app looks it up by itself once the Mac is back. A message that was not sent gives the reason with **Retry**, **Edit** and **Dismiss**, and Dismiss can be undone. When nobody can say whether it arrived, Tamok tells you that instead of guessing, and warns before you send it again. It never resends without a tap.
- Added sending in the background: a message with photos or files keeps uploading after you leave the app, with iOS's own progress view where the system allows it. Retry reuses the files the Mac already has, and an upload that dropped continues where it stopped. Progress and failures show in one place, the message's own bubble.
- Added an **Active** filter to the inbox, like Tamok Workspace's sidebar: a green dot and the live number of sessions that are working or need you (or whose subagents are still at work). One tap shows only those sessions in every grouping, with pinning, parking and search; **Clear** shows every session again. The choice is remembered on the device.
- Fixed VoiceOver in Chat: messages now speak their text and then their time. Before, only the time was read.
- VoiceOver now says which agent an inbox session runs, together with its model. Since 1.0.6 only the icon showed it.
- Collapsing a long tool group from its pinned header brings you back to that group again, instead of leaving it hidden behind the session header or further up.
- Fixed Search at large text sizes when the Broadcast button is shown: the second magnifying glass had no room and took no taps. The one in the toolbar now brings a scrolled-away search field back.
- **Retry** now answers: on the "Can't reach" screen and on a dropped machine's banner it turns into **Connecting…** while the attempt runs, then says why it failed and when Tamok tries again. Tapping again no longer restarts an attempt that is under way, so a slow mobile connection gets the time it needs. Connecting that takes long says so and offers Retry, and a phone without a network says that instead. The wordmark and machine pill stay at the left edge in every state, and search is off while there is nothing to search.
- When the phone is unpaired from a Mac while connected, it asks you to pair again at once. Before, a message or tap in progress could end with "Connection problem: closed (1008: device unpaired)".
- The chat composer opens once, when you tap the field, and then stays still: the text has the full width on top, with `+`, the model and the buttons in fixed places below. Neither a longer text nor the agent starting or stopping moves them any more, and the placeholder is no longer cut off by the model name.
- Tap a file in the composer to preview it before you send it: photos with zoom, PDFs and text. Swipe between the files; closing the preview brings back the draft and the keyboard. The remove button is now a full-size target.
- Fixed "This prompt was already answered or has changed on the Mac" on ordinary messages sent as you left the app: the phone refused them itself. With Workspace 0.3.6 the Mac now checks, as it types, that the same agent and conversation is still there.
- Fixed the app staying on the old connection for up to a minute after the iPhone moved between Wi-Fi and mobile data, when that connection answered late.

## 1.0.7

- Added one-tap **Stop & Send** (`↑`) alongside **Keep in draft** (`✓`) on the inline dictation bar, opt-in **Auto-Send after dictation** (off by default, with adaptive ambient silence detection, cancelable countdown, and a strict safety firewall), and per-session **Hands-Free (AirPods)** conversation mode (continuous single `.playAndRecord` audio session for Lock Screen continuity, Read Aloud → auto-reopen microphone, barge-in, AirPods stem-mute pause, and spoken approval alerts that never auto-approve permission prompts).
- Added a minimalist **Chat sync indicator** beside the Chat / Terminal / Changes switch (zero extra height while reading): shows a subtle spinner (`Syncing…`) while connecting, returning from background, or checking for newer messages, briefly confirms `Up to date` once the host answers, then settles to a quiet `● Live` pill.
- Tap the sync pill or pull down to refresh Chat at any time to run a read-only sync check with the Mac; when the link drops or reconnects, a slim `Reconnecting…` or `Offline · cached` banner with one-tap **Retry** now appears on Chat, Terminal, and Changes alongside improved terminal scrollback pull.
- Fixed the expanded Today / Earnings card in Compact Cockpit so it collapses back to the pulse bar on a single tap, and improved repository logo caching and retry handling across paired hosts.
- Improved guidance for terminal prompts that require live-screen inspection (such as Codex hook-trust dialogs): Chat cards now explain why direct taps are locked, mark locked choices with a lock icon, present a prominent **Open live terminal** pill button, show a loading indicator while the live screen arrives, and display full-width readable choice buttons with clear step-by-step instructions inside the live terminal bar.

## 1.0.6

- Redesigned the iPhone home screen as a **Compact Cockpit**: unified live usage quotas and Today / Njunis status into a single 38 pt pulse bar (tap Today to expand inline), moved Search behind a top-right magnifying-glass button, streamlined live single-Mac status to a single-line pill, hid the multi-host tab when only one Mac is paired, tightened session cards to three clean lines (moving CPU/RAM badges to an opt-in Sort menu toggle and stripping backend plumbing tags), and stripped mDNS duplicate suffixes like `(5)` from host names.
- Added **hierarchical notification rules** (`Global → Repo → Worktree → Tab`) and one-shot **Ping Once When Done** from session menus and settings, synced with Tamok Workspace and `tamok-host`.
- Fixed an `AVAudioNode.installTap` crash when starting voice dictation across audio route switches or while Read Aloud was active, by using a fresh `AVAudioEngine` per session and validating hardware input formats before installing the tap.
- Added **Settings → About → Open-Source Licenses**: the full licence and notice texts of every bundled component (`THIRD-PARTY-NOTICES.txt`), selectable and searchable with Find.
- Made crash reporting opt-in: nothing is sent until you turn on **Settings → About → Crash reports**.
- Replaced the OpenCode agent mark with Tamok's own original icon and updated dictation vocabulary to lowercase `rosta`.

## 1.0.5

- Unblocked mobile approval of terminal-screen permission prompts (including modern Claude Code rule-framed and fork-agent Bash prompts) in both Chat and Terminal: complete prompts can be approved directly in Chat or after paged review, while clipped or unfamiliar prompts open in the live Terminal with an inline bottom approval bar (`1. Yes`, `2. No`, …) verified against the live screen before writing (keeping standing "don't ask again" choices and one-tap push approvals blocked).
- Fixed **Read Aloud** looping the last spoken reply after completion when long transcripts arrive split across multiple `replace=true` WebSocket frames, shift entry IDs, or reload across app switches.
- Replaced SwiftUI `.textSelection(.enabled)` with native read-only UIKit word-and-range text selection handles directly on chat text (assistant Markdown, code blocks, and user bubbles), while keeping whole-message actions (**Read aloud**, **Copy message**, **Copy date and time**) on the side gutter beside each card and the footer bar below (plus a one-tap Copy icon on assistant replies).
- Split `UsageStrip.body` for clean compilation under Xcode 27.3.

## 1.0.4

- Added rich Markdown rendering (`https`-only links, headings, lists, blockquotes) and syntax-highlighted code blocks with one-tap Copy in Chat replies.
- Added one-tap inline live voice dictation with real-time waveform visualization and Wispr Flow keyboard preservation, fixed ~2-second pauses discarding earlier dictated text, and streamed live voice dictation directly into the Mac terminal's input line without pressing Enter until Send.
- Upgraded **Read Aloud** with Previous, Play/Pause, Next, speed, and Stop controls (with reply position and preview), continued playback on the Lock Screen and via Control Center / AirPods, fixed replaying older replies after dictation stops, and added **Change Voice…** listing installed system voices (Premium and Enhanced first) with spoken samples saved per language.
- Compacted Inbox cards onto slimmer single-line metadata rows (removing raw `keeper` / `hook` tags), added Claude, Codex, and Gemini icons to the usage bar, fixed swipe-to-close hit-testing with explicit confirmation and toast feedback, deduplicated hook-observed sessions, and silently cleared resolved Lock Screen notifications when answered on Mac.
- Starting a new agent now opens straight into its Chat view (and defaults to **Tamok Workspace (rosta)** on updated hosts), with reliable delivery of long multi-line prompts, initial launch briefs, and Stop / Interrupt controls on rosta sessions.

## 1.0.3

- Added remote session renaming so custom terminal and agent titles sync cleanly between iPhone and Tamok Workspace.
- Added remote closing for managed rosta terminal sessions with explicit confirmation and active-work safety checks, plus swipe-to-close gestures on inbox cards.
- Added on-demand remote Git worktree storage inspection and safe cleanup directly from iPhone.
- Prioritized live working sessions above idle shells in the inbox, restored continuous back-scroll history inside the live terminal view, and fixed Unicode and spaced file paths in Changes and Diff.
- Extended queued message echo matching to 60 minutes, preserved Ghostty cursor-forward spacing in live terminal cards, and resolved screen-tour layout and voice-accessibility polish findings.

## 1.0.2

- Added compact live CPU and memory usage indicators directly on inbox session cards for managed rosta and host-observed sessions.
- Improved inbox card legibility and paired-host deduplication when Tamok Workspace runs with bundled rosta sessions.
- Added an optional Njunis time-capture onboarding step and Settings Integrations section.

## 1.0.1

- Paginated large tool-call groups in Chat so long coding-agent runs expand without CPU spikes or stalls, and anchored chat scrolling reliably inside `LazyVStack`.
- Updated the Tamok app icon to **Aurora Crest (D4)** with higher legibility on the iPhone Home Screen and Dynamic Island.
- Improved live Claude, Codex, and Gemini usage quota display, 1-click QR pairing reliability, and long-running permission approval hold windows.

## 1.0.0

- First public App Store release of **Tamok for iPhone** (iOS 26+) for watching and steering Claude Code, Codex, Google Antigravity (`agy`), OpenCode, and Pi sessions over your own Tailscale network.
- Native Inbox with live status grouping (`Needs you`, `Working`, `Failed`, `Idle`), multi-host switching, usage quotas, and Live Activities.
- Explicit tap-to-approve permission cards, Chat transcript viewer with inline attachments, live interactive Terminal with Keys sheet, Changes & Branch Diff review with inline PR comments, and end-to-end encrypted push notification previews (ChaChaPoly).
