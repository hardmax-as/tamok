---
title: Troubleshooting & FAQ
description: Solutions for Tailscale MagicDNS/HTTPS setup, macOS bundled host registration, usage quotas, GitHub CLI sign-in, and sending scrubbed diagnostics.
section: security-benchmarks
order: 3
keywords: [troubleshooting, faq, errors, tailscale, smappservice, usage, quotas, gh, permissions, support]
---

## "macOS cannot find the bundled service" in Local Host Setup

1. Make sure **Tamok Workspace.app** has been copied into `/Applications` and launched from `/Applications` — not directly from the mounted `.dmg` volume.
2. Check **System Settings → General → Login Items &amp; Extensions** and verify that **Tamok Workspace** is allowed in the background.
3. Reopen **Local Host Setup…** and click **Refresh**, then **Enable Host**. If you were running an older build prior to `0.2.14`, download the latest notarized DMG (`0.3.3`) which normalizes bundle permissions automatically.

## iPhone cannot reach my Mac over Tailscale

Check these three items in order:

1. **Same Tailscale account:** Confirm both your Mac and iPhone are connected in the Tailscale app under the same tailnet.
2. **MagicDNS &amp; HTTPS enabled:** Open your [Tailscale Admin Console → DNS](https://login.tailscale.com/admin/dns) and verify both **MagicDNS** and **Enable HTTPS** are turned on.
3. **Publish route active:** Reopen **Tamok Workspace → Local Host Setup…** and verify the Tailscale HTTPS route on port `8443` shows green. Click **Publish on Tailscale &amp; Show QR** to repair the route automatically if needed.

## Usage limits show "unknown" or miss Gemini / Claude

- **Claude after a weekly reset:** If your Claude 5-hour or weekly window just reset to zero usage, the provider stays visible in the popover until the next recorded turn updates the window.
- **Gemini (`agy` / Antigravity):** Make sure you are signed in with `agy` in a terminal (`agy usage --json` works) and running Tamok Workspace `0.2.4+`, which merges live loopback `tamok-host` `/plan-usage` readings directly with extended CLI teardown timeouts.

## GitHub Pull Request Inspector says `gh` is not signed in

Click **Sign in in Terminal** directly inside the Pull Request Inspector or Repo Stats popover — Workspace opens a visible terminal tab running `gh auth login` so you can authenticate cleanly with your browser.

## `Option` key does not type `@`, `{`, `}`, `[`, `]` on Nordic / European keyboards

Open **Settings (<kbd>⌘</kbd><kbd>,</kbd>) → Terminal → Option as Meta**:

- Set it to **Off** to preserve macOS standard diacritics and special characters on both Option keys, or
- Set it to **Left Option** to get Emacs/shell `Meta` shortcuts on the left key while keeping **Right Option** free for international symbols (`@`, `€`, `{`, `}`, `[`, `]`, `~`, `|`).

## How to send feedback or report a bug

- **Inside Tamok Workspace:** Choose **Help → Send Feedback…** — one-click delivery directly to Hardmax AS with opt-in locally scrubbed diagnostics (zero session content or secrets).
- **Email &amp; Support:** Visit [/support](/support) or email [support@hardmax.no](mailto:support@hardmax.no).
- **Latest releases:** Check the [Changelog](/changelog) to verify whether a fix is already live on Sparkle or the App Store.
