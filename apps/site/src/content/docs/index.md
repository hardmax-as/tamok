---
title: What is Tamok?
description: A native macOS workspace, iPhone companion, host daemon, and Zig terminal keeper for coding agents running on your own machines over Tailscale.
section: start-here
order: 1
popular: true
popularDesc: Architecture, governing privacy rule, and how Workspace, rosta, and iPhone fit together.
keywords: [overview, intro, tamokdalen, rostadalen, open source, apache]
media: pair
---

**Tamok** is a free, open-source (**Apache-2.0**) cockpit for CLI coding agents — **Claude Code**, **Codex**, **Google Antigravity (`agy` / Gemini)**, **OpenCode**, **Pi**, **Kimi Code**, and 25+ additional agent CLIs — running on your own Macs and Linux machines.

It is named after **Tamokdalen**, and its built-in terminal keeper **rosta** is named after **Rostadalen** — two valleys in Troms whose rivers meet in Målselv, Northern Norway.

<div class="doc-callout" data-tone="security">
  <p class="doc-callout-title">The rule that governs everything</p>
  <p><strong>Your agents, your machines, your network:</strong> Tamok may watch freely, but it only types into an existing session when you explicitly tap, and session data never leaves your own network unless you turn on optional push previews.</p>
</div>

## What ships in Tamok

Tamok is built from three native layers with zero Electron runtime and no required cloud account:

1. **Tamok Workspace (macOS 26+, Universal2):** A native SwiftUI &amp; AppKit desktop workspace with Metal-rendered terminals, Git worktrees, split panes, tear-off windows, built-in Files / Changes / Diff / Pull Request inspectors, live agent usage limits, and a customizable Liquid Glass status bar.
2. **rosta (`tamok-keeper`, Zig + `libghostty-vt`):** One minimal ~1.16 MiB keeper process per terminal session. Keeps coding agents and shells alive across Workspace quits and Sparkle updates, isolates crashes to a single tab, supports wide PTYs up to `500 × 200`, and parses `OSC 7501` status and `OSC 7577` resume metadata.
3. **Tamok for iPhone (iOS 26+) &amp; `tamok-host` (Swift):** Connects directly to your Mac or Linux machine over your private Tailscale network (`tailscale serve`). Inspect chats, diffs, and live terminals, approve hook-backed permissions with one tap, speak follow-up prompts, and get push alerts the moment an agent needs you.

## Where to go next

<div class="doc-card-grid">
  <a class="doc-card" href="/docs/installation">
    <span class="doc-card-eyebrow">Start Here</span>
    <strong>Installation</strong>
    <span>Download Tamok Workspace (Universal2 DMG), scan the iPhone App Store QR code, or build the Linux host preview.</span>
  </a>
  <a class="doc-card" href="/docs/quickstart">
    <span class="doc-card-eyebrow">3 Minutes</span>
    <strong>Quickstart &amp; QR Pairing</strong>
    <span>Turn on the bundled host, publish on Tailscale in one click, and pair your iPhone with a single QR scan.</span>
  </a>
  <a class="doc-card" href="/docs/architecture">
    <span class="doc-card-eyebrow">Deep Dive</span>
    <strong>Architecture &amp; rosta</strong>
    <span>How direct in-process rosta sockets, kernel peer verification, and multi-adapter discovery work under the hood.</span>
  </a>
  <a class="doc-card" href="/docs/shortcuts">
    <span class="doc-card-eyebrow">Reference</span>
    <strong>Keyboard Shortcuts</strong>
    <span>Every navigation, split, find-bar, zoom, inspector, and Command Palette shortcut in Tamok Workspace.</span>
  </a>
</div>

## Why developers switch to Tamok

- **Native performance on laptop batteries:** Across 50 balanced clean-profile AC rounds, Tamok Workspace idles at **46.2 MiB RAM**, **0.04% idle CPU**, and **0.5 wakeups/s** (1 process) — and the full Mac + iPhone stack (Workspace + `tamok-host`) uses **51.2 MiB** across 2 processes, the lowest of every native and Electron workspace tested (vs. 83–244 MiB native and 545–871 MiB Electron). See [Benchmarks &amp; Methodology](/docs/benchmarks).
- **Agnostic by design:** Never locks you into one vendor or terminal multiplexer. Tamok discovers sessions across rosta, `zmx`, `tmux`, Zellij, WezTerm, kitty, cmux, `herdr`, Rex, OpenCode, Pi, Orca, SupaCode, Paradev, T3 Code, and plain terminals (Ghostty, iTerm2, Terminal.app) without hijacking `~/.claude` or `~/.codex`.
- **Sessions outlive app updates:** Updating or quitting Tamok Workspace never kills your running Claude Code or Codex turns — rosta keeps every PTY and up to 64 MiB of compressed scrollback intact.
- **Real mobile steering, not read-only monitoring:** Official hook-backed approvals show the full command or tool request before offering **Allow**, and every write is bound to your explicit tap.
