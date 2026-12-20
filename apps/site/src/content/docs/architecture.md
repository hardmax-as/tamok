---
title: Architecture & rosta
description: How Tamok's three layers — rosta (Zig), tamok-host (Swift/Hummingbird), and native Apple clients — work together with minimal memory and zero cloud lock-in.
section: workspace
order: 1
popular: true
popularDesc: Inside rosta (Zig + libghostty-vt), direct kqueue transport, and the rosta CLI.
keywords: [architecture, rosta, zig, libghostty, tamok-keeper, tamok-host, hummingbird, protocol, tmux, zmx]
---

Tamok is engineered as three clean, decoupled layers that all run on your own hardware. Every layer speaks a versioned, documented interface — nothing assumes a single terminal or agent vendor.

## The three layers

### 1. rosta (`tamok-keeper`, Zig + `libghostty-vt`)

**rosta** is Tamok's bundled open-source terminal session keeper, written in **Zig** on top of `libghostty-vt` and named after Rostadalen in Målselv, the valley next to Tamokdalen. Instead of sharing one monolithic server process across every session, rosta spawns one tiny, isolated keeper process per terminal:

- **Physical footprint:** `1.02–1.09 MiB` detached, `1.05–1.16 MiB` attached — lighter than `zmx`, `tmux`, `screen`, `shpool`, and `zellij`, and matching raw byte-passthrough tools (`dtach`, `abduco`) while maintaining a full VT screen emulator.
- **Crash isolation:** A wedged shell or misbehaving TUI only affects its own keeper process — never your other 20 running coding agents.
- **Wide PTY &amp; scrollback:** Supports terminal grids up to **`500 × 200`** cells and compresses up to **64 MiB** of scrollback history in place for instant reattach and mobile back-scrolling.
- **Protocol-native signals:** Parses **`OSC 7501`** (explicit program status: working, waiting, idle, error) and **`OSC 7577`** (crash-surviving agent resume metadata) directly inside the keeper so state survives client disconnects.
- **Kernel-verified writes:** On macOS, managed write grants verify the connecting peer via `LOCAL_PEERTOKEN` kernel audit tokens and Hardened Runtime Apple Team ID checks. On Linux, peer checks enforce same-UID `SO_PEERCRED` plus `/proc/<pid>/exe` binary verification.

### 2. `tamok-host` (Swift 6 + Hummingbird 2)

`tamok-host` is the local daemon bundled inside Tamok Workspace (or built from source on macOS and Linux/WSL2):

- **Loopback-only HTTP + WebSocket:** Listens strictly on `127.0.0.1` (`47800` by default) and is exposed privately to your devices via `tailscale serve` (or an explicit `tamok ssh-tunnel`).
- **One adapter interface:** Discovers sessions uniformly across **rosta**, **`zmx`**, **`tmux`**, **Zellij**, **WezTerm**, **kitty**, **cmux**, **`herdr`**, **Rex**, **OpenCode**, **Pi**, and read-only/hook-based sources (**Orca**, **SupaCode**, **Paradev**, **T3 Code**, and **plain terminals**).
- **Resilient sync protocol (`TamokProtocol`):** Sequence-numbered WebSocket events with snapshot resume (`seq` + snapshot), bounded caches, and strict size/timeout caps on all untrusted terminal and transcript files.

### 3. Native clients (Swift 6, SwiftUI &amp; AppKit)

- **Tamok Workspace (macOS):** Attaches directly to local rosta Unix sockets in-process (`LocalRostaTransport`) over a single shared `kqueue` — **zero attach subprocesses per tab**, Metal rendering with `CVDisplayLink` frame pacing, and deferred reclamation of hidden Metal drawables after 2 seconds so 16 open tabs hold steady around `160 MiB` total.
- **Tamok for iPhone (iOS):** Connects directly over your tailnet to one or more paired hosts, rendering structured chat, tool calls, inline diffs, live terminals, and explicit approval cards.

## rosta vs. `tmux` and `zmx`

| Property | rosta (`zig`) | `zmx 1.0.2` | `tmux 3.8` |
|---|---|---|---|
| **Architecture** | 1 isolated keeper per session | 1 daemon per session | 1 shared server for all sessions |
| **Detached server RAM** *(cloud VM)* | **1.02 MiB** | 2.60 MiB | 2.90 MiB *(shared)* |
| **Attached total RAM** *(cloud VM)* | **11.69 MiB** | 14.49 MiB | 16.30 MiB |
| **Echo latency p50 / p99** *(cloud VM)* | **0.219 / 0.374 ms** | 0.244 / 0.494 ms | 0.358 / 0.619 ms |
| **In-process Workspace attach** | **1.16 MiB/tab (0 extra procs)** | 4.28 MiB/tab (+1 proc/tab) | Requires external client |
| **Wide PTYs up to `500 × 200`** | Yes | Limited | Yes |
| **`OSC 7501` / `OSC 7577` native** | Yes | No | No |
| **Verified signed write grants** | Yes (`LOCAL_PEERTOKEN`) | No | No |

<div class="doc-callout" data-tone="note">
  <p class="doc-callout-title">Honest trade-off vs. tmux</p>
  <p>Because <code>tmux</code> shares a single server process across all sessions, 32 completely idle sessions take ~2.8 MiB total in <code>tmux</code> versus ~35 MiB across 32 isolated rosta keepers. rosta trades ~1 MiB per idle session for strict crash isolation, instant per-session reattach, zero attach processes in Workspace, and native agent-status metadata.</p>
</div>

## Using the `rosta` CLI directly

rosta ships with full `zmx`-compatible CLI ergonomics plus pane splits and restart-surviving layouts. A tiny ~50 KB native C `rosta-attach` helper is `execv`'d on attach (`2.42 MiB` combined keeper + client).

<div class="code-tabs" data-code-tabs data-sync-key="rosta-cli">
  <div class="code-tabs-bar" role="tablist" aria-label="rosta CLI examples">
    <button type="button" role="tab" data-tab="sessions" aria-selected="true">Sessions</button>
    <button type="button" role="tab" data-tab="splits" aria-selected="false">Splits &amp; Layouts</button>
    <button type="button" role="tab" data-tab="inspect" aria-selected="false">History &amp; Automation</button>
  </div>
  <div class="code-tabs-panel" role="tabpanel" data-tab="sessions">

```sh
# Start a named persistent session and attach
rosta new api-refactor -- claude

# List active sessions (human or JSON)
rosta ls
rosta ls --json

# Attach, detach (Ctrl-]), or kill a session
rosta attach api-refactor
rosta kill api-refactor
```

  </div>
  <div class="code-tabs-panel" role="tabpanel" data-tab="splits" hidden>

```sh
# Split an existing session into panes
rosta split api-refactor --horizontal -- codex

# Save and restore persistent workspace layouts across restarts
rosta layout save backend-sprint
rosta layout ls
rosta layout show backend-sprint
rosta layout restore backend-sprint
```

  </div>
  <div class="code-tabs-panel" role="tabpanel" data-tab="inspect" hidden>

```sh
# Inspect live screen or scrollback history
rosta history api-refactor --screen
rosta history api-refactor --scrollback
rosta history api-refactor --vt

# Tail live output or wait for exit
rosta tail api-refactor
rosta wait api-refactor
```

  </div>
</div>

Externally started `rosta` sessions are discovered automatically by both Tamok Workspace and `tamok-host`.
