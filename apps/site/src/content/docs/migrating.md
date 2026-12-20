---
title: Migrating from Orca, SupaCode & tmux
description: How Tamok maps to workflows from Orca, SupaCode, tmux, and zmx — and how to test side by side without interrupting running agents.
section: start-here
order: 4
keywords: [migration, orca, supacode, tmux, zmx, herdr, rex, switch, compare]
---

You never have to close your existing tools to try Tamok. Because `tamok-host` is adapter-based, it observes running sessions across multiple multiplexers and desktop apps simultaneously so you can migrate one tab or repository at a time.

## Moving from Orca

If you currently run coding agents in **Orca**, here is how the core workflows map to Tamok:

| Workflow | Orca | Tamok |
|---|---|---|
| **Desktop stack** | Electron (macOS, Linux) | Native SwiftUI + AppKit (macOS 26+) |
| **Session persistence** | Desktop runtime | Bundled **rosta** (Zig) keeps PTYs alive across quits and updates |
| **Mobile control** | Orca Mobile (iOS &amp; Android) | Native iPhone app over your own Tailscale tailnet — chat, approvals, diff, live terminal, voice |
| **Usage quotas** | Desktop status view | Live Claude, Codex, and Gemini quotas + scoped multi-account switching on both Mac and iPhone |
| **Inspectors** | Editor &amp; Changes | Drag-resizable Files (<kbd>⌘</kbd><kbd>⌥</kbd><kbd>F</kbd>), Changes/Diff + Commit/Push/PR (<kbd>⌘</kbd><kbd>⌥</kbd><kbd>C</kbd>), and Pull Request (<kbd>⌘</kbd><kbd>⌥</kbd><kbd>P</kbd>) |
| **Zero-downtime trial** | — | Keep Orca open — `tamok-host` shows running Orca sessions in your iPhone inbox (read-only) while you test |

### Soft transition from Orca
1. Install Tamok Workspace and add the same repositories in the sidebar (**+**).
2. Press <kbd>⇧</kbd><kbd>⌘</kbd><kbd>R</kbd> (**Resume Conversation…**) to continue any recent Claude Code, Codex, Antigravity, OpenCode, or Pi conversation inside a new persistent rosta tab.
3. Configure your preferred external editor (Zed, Cursor, VS Code, Neovim, Xcode) in **Settings → General → Default Editor**.

## Moving from SupaCode &amp; `zmx`

Tamok Workspace was built to feel immediately familiar to SupaCode users while replacing external `zmx` attach overhead with bundled **rosta**:

- **Zero attach subprocesses per tab:** Workspace attaches directly to rosta Unix sockets in-process over a single shared `kqueue`, reducing helper RAM by **73%** compared to `zmx` (`1.16 MiB/tab` vs `4.28 MiB/tab`).
- **Existing `zmx` sessions still work:** `tamok-host` continues discovering and attaching to existing `zmx` sessions. You can right-click any imported tab and choose **Continue in New Terminal…** to move a Claude, Codex, or Antigravity session seamlessly onto rosta.
- **Native mobile companion included:** Every rosta tab is immediately visible, readable, and steerable from Tamok for iPhone with verified `LOCAL_PEERTOKEN` write grants.

## Using Tamok alongside `tmux`, `herdr`, Rex &amp; plain terminals

You do not need to use Tamok Workspace at all to benefit from `tamok-host` and Tamok for iPhone:

- **`tmux` &amp; `zmx`:** Discovered automatically by `tamok-host`. Keep using your existing Ghostty, iTerm2, or Alacritty setup on Mac or Linux while watching and steering sessions from your iPhone.
- **Superlogical Rex:** Supported natively via the `RexSource` adapter with recipient-verified writes and `OSC 7501` status parsing.
- **Plain terminals (Ghostty, iTerm2, Terminal.app):** Installing Tamok's optional Claude Code or Codex hooks gives live inbox status, transcript chat, and hook-backed approval cards even for agents started outside any multiplexer.
- **Read-only discovery:** Active sessions in Paradev, Orca, and T3 Code appear read-only in the inbox so you never lose track of an agent regardless of where you launched it.
