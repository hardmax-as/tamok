---
title: 3-Minute Quickstart
description: Enable the bundled host, publish on Tailscale with one click, pair Tamok for iPhone via QR code, and optionally install agent hooks.
section: start-here
order: 3
popular: true
popularDesc: Step-by-step setup from first launch to live iPhone pairing with zero terminal commands.
keywords: [quickstart, setup, tailscale, qr code, pairing, hooks, onboarding, magicdns, https]
---

You can go from a fresh install to steering live coding agents from your iPhone in under three minutes — with **zero required terminal commands** and **no Tamok account**.

## Step 1: Open Tamok Workspace and add a repository

1. Launch **Tamok Workspace** from `/Applications`.
2. In the first-run onboarding wizard (or via the **+** button in the sidebar), add one or more local Git repositories or plain folders.
3. Choose your preferred appearance (**System**, **Tamokdalen**, **Dark**, or **Light**) and press <kbd>⌘</kbd><kbd>T</kbd> to open your first rosta terminal tab.

## Step 2: Enable the bundled host

1. Open **Tamok Workspace → Local Host Setup…** (or click **Pair iPhone (QR)…** from the app menu).
2. Click **Enable Host**. Workspace registers the bundled `tamok-host` daemon via macOS `SMAppService` listening strictly on loopback (`127.0.0.1:47800`).
3. Keep **Keep Mac Awake** set to **While Working** (recommended) so your Mac stays awake while coding agents are actively working even if your display locks.

## Step 3: Publish on Tailscale &amp; show QR

Inside **Local Host Setup…**, Workspace checks your Tailscale state automatically and guides you through the exact next click:

1. If Tailscale is not installed or signed in yet, click **Install Tailscale…** or open the Tailscale menu-bar app and sign in to your free account.
2. Ensure **MagicDNS** and **HTTPS Certificates** are enabled on the **DNS** page of your [Tailscale Admin Console](https://login.tailscale.com/admin/dns) (Workspace provides a direct **Enable HTTPS in Tailscale Admin…** shortcut button if needed).
3. Click **Publish on Tailscale &amp; Show QR**. Workspace runs `tailscale serve` privately on port `8443` within your tailnet and immediately displays a scannable one-time pairing QR code.

<div class="doc-callout" data-tone="tip">
  <p class="doc-callout-title">Zero public exposure</p>
  <p><code>tailscale serve</code> (not Funnel) exposes your host exclusively inside your private Tailscale tailnet with automatic TLS certificates and <code>Tailscale-User-Login</code> identity verification.</p>
</div>

## Step 4: Scan on iPhone

1. Open [Tamok for iPhone](https://apps.apple.com/app/id6840112966) (with Tailscale connected on the same account).
2. Tap **Scan the QR code** and point the camera at the QR code on your Mac.
3. The pairing code is single-use and stored hashed; your phone receives a 256-bit per-device bearer token stored in the iOS Keychain.
4. Enable push notifications when prompted so you hear immediately when an agent needs input or finishes a long run.

## Step 5: Install optional agent hooks (recommended)

For real-time **Needs you** permission cards (showing the full tool command before offering **Allow** or **Deny** on iPhone), install Tamok's additive hooks for Claude Code and Codex:

- From iPhone or Workspace, open **Host Settings → Hooks** and review the exact JSON diff before applying.
- Tamok writes a timestamped backup first, merges additively alongside existing user hooks, and can remove its entries cleanly at any time.
- Tamok **never** redirects `~/.claude`, `CLAUDE_CONFIG_DIR`, `~/.codex`, or `CODEX_HOME`.

## Step 6: Start or resume an agent

- Click any **Quick Agent Launcher** icon in the Workspace top bar (Claude, Codex, Gemini/Antigravity, OpenCode, Pi) to start a new agent in the focused worktree.
- Or press <kbd>⇧</kbd><kbd>⌘</kbd><kbd>R</kbd> (**Resume Conversation…**) to pick up an existing Claude Code, Codex, Antigravity, OpenCode, or Pi session inside a persistent rosta tab.

Your session appears live in Tamok for iPhone within a second.
