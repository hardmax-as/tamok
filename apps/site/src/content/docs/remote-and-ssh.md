---
title: Direct SSH Worktrees & Cross-Host Handoff
description: Open remote Git worktrees over /usr/bin/ssh with zero stored credentials, forward listening dev ports safely, connect via SSH tunnels, and hand off sessions between paired Macs.
section: iphone-remote
order: 2
keywords: [ssh, remote, worktrees, tunnel, port forwarding, handoff, cross-host, tailscale]
---

Whether your code lives on a second Mac, a cloud Linux devbox, or a home server, Tamok supports remote workflows without storing SSH passwords or weakening loopback security.

## Direct SSH Worktrees in Workspace

Add remote Git hosts straight into the Tamok Workspace sidebar:

1. Click **+** → **Add SSH Repository…** (or pick an entry directly from your existing `~/.ssh/config`).
2. Workspace discovers remote Git worktrees read-only over `/usr/bin/ssh` using your system SSH keys and agent — **zero credentials are stored by Tamok**.
3. Clicking any remote worktree launches an interactive `ssh -t` tab wrapped inside a local **rosta** keeper so your terminal history and tab layout stay intact.

## Explicit Cross-Host Session Handoff

Working on a desktop Mac Studio and heading out with your MacBook Pro (or vice versa)?

Use **Session Handoff** to transfer an active task explicitly to another paired Tamok host:

- Packages the active Git branch, unpushed commits, uncommitted changes, untracked files, and an optional prompt note.
- Materializes them cleanly on the target host inside an isolated `handoff/` Git worktree — never overwriting `main` or touching existing checkouts.
- Always initiated by an explicit user tap.

## Listening Dev-Server Ports &amp; Click-to-Tunnel

When a coding agent starts a dev server (`localhost:3000`, `5173`, `8080`, etc.), Tamok detects listening ports automatically while filtering out internal agent sockets and ephemeral OS ports:

- Remote listening ports are clearly labeled with their host name rather than an ambiguous `localhost`.
- Click a remote port chip to open an explicit loopback tunnel to your local Mac; closing the tunnel tears down the forward immediately.

## Optional SSH Tunnel Transport (`tamok ssh-tunnel`)

When Tailscale is unavailable on a remote machine running `tamok-host`, you can open an explicit, hardened SSH local port forward:

```sh
# Dry-run: validate parameters and print the exact ssh command
tamok ssh-tunnel alice@devbox.example.com --local-port 47800 --remote-port 47800 --print

# Open the hardened loopback-only tunnel
tamok ssh-tunnel alice@devbox.example.com --local-port 47800 --remote-port 47800
```

### Hardening rules enforced automatically
- **Loopback bind only (`127.0.0.1`):** Wildcard (`0.0.0.0`, `*`) and LAN addresses are always rejected.
- **No shell execution:** Invokes `/usr/bin/ssh` directly with a validated argument array (`-N -T`, `ExitOnForwardFailure=yes`, `ServerAliveInterval=30`, `ServerAliveCountMax=3`).
- **Full device auth preserved:** The remote `tamok-host` still binds `127.0.0.1` only and still enforces per-device 256-bit bearer tokens on `/v1/device` and `/v1/ws`.
- If the remote host also runs `tailscale serve` with `"requireTailscaleIdentity": true`, keep that enabled for Tailscale-only access and disable it only when you intentionally connect over a trusted SSH key tunnel.
