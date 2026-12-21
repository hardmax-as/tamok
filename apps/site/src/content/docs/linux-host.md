---
title: Linux & WSL2 Host Preview
description: Build and run tamok-host on Linux (x86_64, aarch64) and Windows Subsystem for Linux 2 with full /proc discovery, SO_PEERCRED auth, and Tailscale Serve.
section: iphone-remote
order: 3
badge: Preview
keywords: [linux, wsl2, ubuntu, arm64, x86_64, systemd, swift, proc, so_peercred]
---

`tamok-host` and `TamokProtocol` build and run natively on **Linux (`x86_64` and `aarch64`)** and **Windows Subsystem for Linux 2 (WSL2)**, letting you watch and steer remote Linux coding agents from Tamok for iPhone or Tamok Workspace.

## Prerequisites

- **Swift 6.2+** Linux toolchain (verified on Ubuntu 24.04 / `swift:6.2-noble`)
- Standard Linux `/proc` and `/sys` filesystems (native Linux and WSL2)
- **Tailscale** (`tailscale serve`) or explicit SSH port forwarding (`tamok ssh-tunnel` / `ssh -L`)

## Building &amp; running on Linux / WSL2

<div class="code-tabs" data-code-tabs data-sync-key="linux-build">
  <div class="code-tabs-bar" role="tablist" aria-label="Linux host build commands">
    <button type="button" role="tab" data-tab="native" aria-selected="true">Build on Linux / WSL2</button>
    <button type="button" role="tab" data-tab="pair" aria-selected="false">Publish &amp; Pair</button>
    <button type="button" role="tab" data-tab="verify" aria-selected="false">Verify via OrbStack / Docker</button>
  </div>
  <div class="code-tabs-panel" role="tabpanel" data-tab="native">

```sh
git clone https://github.com/hardmax-as/tamok.git
cd tamok
swift build --package-path packages/host --product tamok-host -c release

# Start the loopback daemon (default 127.0.0.1:47800)
packages/host/.build/release/tamok-host serve
```

  </div>
  <div class="code-tabs-panel" role="tabpanel" data-tab="pair" hidden>

```sh
# Publish privately on your tailnet (HTTPS port 8443)
tailscale serve --bg --https=8443 http://127.0.0.1:47800

# Mint a one-time pairing code for Tamok for iPhone
packages/host/.build/release/tamok-host pair
```

  </div>
  <div class="code-tabs-panel" role="tabpanel" data-tab="verify" hidden>

```sh
# From macOS with OrbStack or Docker installed:
# runs protocol + host tests inside swift:6.2-noble and cross-compiles rosta
scripts/test-linux
```

  </div>
</div>

## Platform parity &amp; security

- **Data directory:** Stored in `$TAMOK_DATA_DIR`, else `$XDG_DATA_HOME/tamok`, else `~/.local/share/tamok` (mode `0700`). Push preview keys are written to `preview-keys.json` with mode `0600`.
- **Authenticated local hook socket (`SO_PEERCRED`):** Enforces `cred.uid == geteuid()` and verifies `/proc/<pid>/exe` matches `/proc/self/exe`, maintaining full parity with macOS `LOCAL_PEERTOKEN`.
- **Process &amp; power inspection:** Reads bounded `/proc/<pid>/*` entries and `/sys/class/power_supply/*` with strict size and entry caps.
- **Adapters on Linux:** `tmux`, `zmx`, `herdr`, Claude Code, Codex, OpenCode, Pi, and Kimi Code adapters all run natively on Linux and WSL2.
- **Cryptography:** Uses `swift-crypto` cleanly under `#if canImport(CryptoKit)` without altering macOS or iOS builds.

## Known limitations vs. macOS

- **Push notifications:** macOS Keychain APNs keys are unavailable on Linux; enable the opt-in end-to-end encrypted push relay if you want iPhone push alerts from a Linux host.
- **Thumbnails &amp; terminal QR rendering:** Full image downloads work; JPEG thumbnail generation and `CoreImage` terminal QR graphics are macOS-only.
- **Phone-initiated Git commits:** Read-only Changes and Branch Diff work on any Git 2.x; phone commits require a Git build supporting `git hook list` (older distro builds such as Ubuntu 24.04's Git 2.43 cleanly refuse phone commits rather than weakening branch verification).
- **WSL2 tip:** Keep repositories inside the native Linux filesystem (e.g. `~/src/...`) instead of `/mnt/c` for fast Git status and watcher performance.
