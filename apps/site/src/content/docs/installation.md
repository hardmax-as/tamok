---
title: Installation
description: Download Tamok Workspace for macOS, install Tamok for iPhone from the App Store, or build tamok-host on Linux and WSL2.
section: start-here
order: 2
popular: true
popularDesc: Direct macOS Universal2 DMG download, iPhone App Store QR code, and system requirements.
keywords: [download, install, dmg, homebrew, brew, app store, qr, sparkle, requirements, macos, ios, linux]
showInstallCards: true
---

## System requirements

| Component | Requirement | Notes |
|---|---|---|
| **Tamok Workspace** | macOS 26+ | Universal2 (`arm64` + `x86_64`) signed with Hardmax AS Developer ID and Apple notarized. Tested on Apple Silicon; Intel Macs running macOS 26 are packaged in the same Universal2 binary. |
| **Tamok for iPhone** | iOS 26+ | iPhone only. Connects directly over your own free Tailscale tailnet. |
| **Tailscale** | Free personal or team account | Required for direct Mac-to-iPhone networking with MagicDNS and HTTPS certificates enabled. Optional for macOS-only Workspace usage. |
| **`tamok-host` (Linux / WSL2)** | Swift 6.2+ on `x86_64` or `aarch64` | Build-from-source preview tested on Ubuntu 24.04 (`swift:6.2-noble`) and WSL2. |

## Install methods

<div class="code-tabs" data-code-tabs data-sync-key="install-method">
  <div class="code-tabs-bar" role="tablist" aria-label="Install method">
    <button type="button" role="tab" data-tab="dmg" aria-selected="true">macOS DMG (Recommended)</button>
    <button type="button" role="tab" data-tab="brew" aria-selected="false">Homebrew</button>
    <button type="button" role="tab" data-tab="cli" aria-selected="false">Terminal / curl</button>
    <button type="button" role="tab" data-tab="linux" aria-selected="false">Linux / WSL2 Host</button>
  </div>
  <div class="code-tabs-panel" role="tabpanel" data-tab="dmg">
    <div class="code-tabs-panel-text">
      <p>1. Download <a href="https://tamok-notify.hardmax.no/v1/download/macos/latest?source=docs">Tamok-Workspace-latest.dmg</a>.</p>
      <p>2. Open the DMG and drag <strong>Tamok Workspace.app</strong> into <code>/Applications</code>.</p>
      <p>3. Launch from <code>/Applications</code>. Both <code>tamok-host</code> and <code>tamok-keeper</code> (rosta) are bundled inside the app — nothing else to install.</p>
    </div>
  </div>
  <div class="code-tabs-panel" role="tabpanel" data-tab="brew" hidden>

```sh
# Homebrew 7 loads casks from third-party taps only after you trust them
brew trust --cask hardmax-as/tap/tamok
brew install --cask hardmax-as/tap/tamok
```

The cask installs the same notarized DMG and puts **Tamok Workspace.app** in `/Applications`. Workspace then updates itself through Sparkle, so `brew upgrade` is not needed to stay current. Tap source: [hardmax-as/homebrew-tap](https://github.com/hardmax-as/homebrew-tap).

  </div>
  <div class="code-tabs-panel" role="tabpanel" data-tab="cli" hidden>

```sh
# Download the latest notarized Universal2 DMG
curl -fL "https://tamok-updates.hardmax.no/Tamok-Workspace-latest.dmg" -o Tamok-Workspace.dmg

# Verify Apple notarization and Developer ID signature after mounting
hdiutil attach Tamok-Workspace.dmg -nobrowse
spctl --assess --type execute --verbose=4 "/Volumes/Tamok Workspace/Tamok Workspace.app"
cp -R "/Volumes/Tamok Workspace/Tamok Workspace.app" /Applications/
hdiutil detach "/Volumes/Tamok Workspace"
```

  </div>
  <div class="code-tabs-panel" role="tabpanel" data-tab="linux" hidden>

```sh
# Requires Swift 6.2+ on Ubuntu 24.04 / Linux / WSL2
git clone https://github.com/hardmax-as/tamok.git
cd tamok
swift build --package-path packages/host --product tamok-host -c release

# Start the loopback host daemon
packages/host/.build/release/tamok-host serve
```

  </div>
</div>

<div class="doc-callout" data-tone="warning">
  <p class="doc-callout-title">Always launch from /Applications</p>
  <p>macOS <code>SMAppService</code> requires the app to live in <code>/Applications</code> before registering the bundled <code>tamok-host</code> background agent. Do not run <strong>Local Host Setup</strong> directly from inside the mounted DMG volume.</p>
</div>

## Automatic updates (Sparkle)

Tamok Workspace uses signed **Sparkle 2** updates backed by EdDSA signatures and Hardmax AS's notarized release feed (`https://tamok-notify.hardmax.no/v1/appcast.xml`, which redirects to the signed feed at `https://tamok-updates.hardmax.no/appcast.xml` and counts only daily aggregate checks by version — never IP addresses or device IDs).

- Check manually anytime from **Tamok Workspace → Check for Updates…**.
- Configure automatic checks or downloads in **Settings (<kbd>⌘</kbd><kbd>,</kbd>) → General**.
- When an update installs and Workspace restarts, your active **rosta** terminals and running coding agents stay alive in the background and reattach automatically. See [Session Persistence &amp; Updates](/docs/session-persistence).
- Browse every macOS and iPhone release note on the [Changelog](/changelog) or subscribe via [RSS](/changelog.xml).

## Installing Tailscale (for iPhone pairing)

If you only want a fast native desktop workspace on your Mac, you can skip Tailscale completely. To connect **Tamok for iPhone**, install Tailscale on both devices and sign in to the same free account:

- **Mac:** [tailscale.com/download/mac](https://tailscale.com/download/mac) (or click **Install Tailscale…** directly inside Tamok's **Local Host Setup** sheet)
- **iPhone:** [Tailscale on the App Store](https://apps.apple.com/app/tailscale/id1470499037)

Next, follow the [3-Minute Quickstart](/docs/quickstart) to enable the host and pair your iPhone with a single QR scan.
