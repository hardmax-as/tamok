---
title: Session Persistence & Updates
description: What happens to your coding agents when you quit, crash, or update Tamok Workspace — and how rosta keeps tabs, scrollback, titles, and detached windows intact.
section: workspace
order: 2
keywords: [persistence, restart, update, sparkle, crash, recovery, scrollback, osc 7577, titles]
---

Most terminal wrappers and Electron coding-agent workspaces tie PTY lifetimes to the desktop UI process: quit the app or install an update and every active Claude Code or Codex turn terminates mid-flight.

Tamok Workspace decouples the UI from the PTY completely via **rosta**.

## What survives a quit, update, or UI crash

| Event | Running coding agents &amp; shells | Scrollback &amp; screen state | Tab titles &amp; detached windows |
|---|---|---|---|
| **Quit Tamok Workspace (<kbd>⌘</kbd><kbd>Q</kbd>)** | Stay alive in `tamok-keeper` | Preserved in keeper (up to 64 MiB compressed) | Restored automatically on relaunch |
| **Install Sparkle update** | Stay alive uninterrupted | Full VT screen &amp; scrollback reattached | Restored automatically — including background unvisited tab names |
| **UI crash or force-quit** | Stay alive isolated per tab | Instant snapshot + scrollback replay | Reattached on reopen |
| **Detached tear-off window closed** | Stay alive | Zero reconnect | Tab docks cleanly back into its home folder |
| **Full Mac reboot** | OS terminates user processes | Resume metadata (`OSC 7577` + agent transcripts) | Use **Resume Conversation (<kbd>⇧</kbd><kbd>⌘</kbd><kbd>R</kbd>)** to pick right back up |

## How reattachment works under the hood

1. When you open a terminal tab in Workspace, Workspace spawns a lightweight `tamok-keeper` process in a session directory managed by rosta and opens a direct Unix domain socket (`LocalRostaTransport`).
2. `tamok-keeper` holds the master PTY file descriptor, runs the `libghostty-vt` terminal state machine, and compresses scrollback chunks in place up to **64 MiB** per session.
3. Because the keeper is an independent process, quitting or updating `Tamok Workspace.app` simply closes the client socket — the shell and coding agent never receive `SIGHUP`.
4. When Workspace launches again (or after Sparkle swaps the app bundle in place):
   - Workspace reconnects directly to each live keeper socket over its shared `kqueue`.
   - Conversation titles on unvisited background tabs are restored immediately without forcing you to click through every tab first.
   - Detached tear-off tabs reopen in their detached window state.
   - `tamok-host` recognizes pre-upgrade keepers cleanly even after the app bundle on disk has been replaced (verifying unlinked post-upgrade keeper processes safely when you explicitly request a remote close from iPhone).

## Crash-surviving resume metadata (`OSC 7577`)

When a Mac reboots or an agent process eventually exits, rosta's `OSC 7577` resume metadata and Tamok's cross-agent index preserve the conversation identity across **Claude Code**, **Codex**, **Google Antigravity (`agy`)**, **OpenCode**, and **Pi**.

Press <kbd>⇧</kbd><kbd>⌘</kbd><kbd>R</kbd> from any folder to resume a past conversation in one click. See [Broadcast &amp; Unified Resume](/docs/broadcast-and-resume).

## Closing sessions intentionally

Because tabs persist across quits, closing a tab deliberately (<kbd>⌘</kbd><kbd>W</kbd>) is the explicit action that terminates a keeper:

- If a terminal is at an idle shell prompt, <kbd>⌘</kbd><kbd>W</kbd> closes the tab immediately without closing the Workspace window.
- If a coding agent or foreground command is active, Workspace asks for confirmation before terminating the session.
- From **Tamok for iPhone**, you can also swipe or use the menu to close managed rosta sessions — guarded by an explicit confirmation and active-work check.
