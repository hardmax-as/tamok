---
title: Security & Trust Model
description: How Tamok enforces explicit user-initiated writes, Tailscale identity allow-lists, hook-backed approvals, kernel peer verification, and end-to-end encrypted push previews.
section: security-benchmarks
order: 1
popular: true
popularDesc: Trust boundaries, Tailscale + Keychain auth, hook-backed approvals, and E2EE push previews.
keywords: [security, privacy, tailscale, e2ee, chachapoly, push relay, approvals, peertoken, apache, license]
---

Tamok is designed around one explicit security boundary:

> **Your agents, your machines, your network: Tamok may watch freely, but it only types into an existing session when the user taps, and session data never leaves the user's own network unless the user turns that on.**

## Network &amp; device authentication

- **Loopback-only listener:** `tamok-host` binds strictly to `127.0.0.1` — never `0.0.0.0` or your LAN interface.
- **Private Tailscale Serve:** Publishing uses `tailscale serve` (private to your tailnet, never public Funnel) with automatic TLS certificates and `Tailscale-User-Login` identity verification against your allow-list.
- **One-time pairing &amp; Keychain tokens:** QR pairing codes are single-use and stored hashed. Pairing mints a unique **256-bit per-device bearer token** stored in the iOS Keychain and revocable individually (`tamok-host devices revoke <id>` or from **Local Host Setup**).
- **Kernel-verified local writes:** On macOS, rosta verifies managed write grants using kernel audit tokens (`LOCAL_PEERTOKEN`) and Hardened Runtime Apple Team ID checks. On Linux, `SO_PEERCRED` verifies same-UID and `/proc/<pid>/exe`.

## Explicit approvals &amp; untrusted terminal input

Session transcripts and terminal output are treated as **untrusted input** (they may contain prompt injection, secrets, or massive payloads):

- **Size caps &amp; timeouts:** Every parser enforces strict byte caps and timeouts, never executes or fetches links found in output, and never logs session contents.
- **Hook-backed approvals &amp; live-verified screen prompts:** Official hook-backed permission cards (Claude Code, Codex, OpenCode) display the **complete requested command or tool invocation** before offering **Allow** or **Deny**. Complete screen-detected permission prompts can also be approved once after review (or via the live Terminal bottom approval bar, verified against the live screen before writing), while standing "don't ask again" / "always allow" choices and one-tap push approvals remain blocked.
- **Safe Git actions:** Commit, Push, and Open PR respect repository Git hooks (never `--no-verify`), require explicit confirmation before pushing to `main`/`master`, and use non-force refspecs.

## Push notifications &amp; end-to-end encrypted previews

Tamok supports two push modes:

1. **Direct host → APNs:** Available if you self-sign with your own Apple APNs key.
2. **Opt-in Tamok Push Relay (`tamok-push.hardmax.no`):** Provided by Hardmax AS for App Store builds.
   - **Minimal fixed alerts:** Without previews enabled, the relay only sees an opaque session reference, an alert kind (`needs-you`, `failed`, `done`, `limit`, `ci-failed`), and an agent label — never your hostname, repository, prompt, or code.
   - **End-to-end encrypted previews (ChaChaPoly):** When you turn on notification previews, `tamok-host` seals the preview payload using your paired iPhone's key **inside the open-source Apache-2.0 client/host code** before sending the ciphertext to the relay. Your iPhone's Notification Service Extension decrypts it locally before displaying it on your Lock Screen.
   - **Zero logs &amp; automatic expiry:** The relay writes no request logs, stores no IP addresses or payloads, and automatically expires registrations after 60 days of inactivity or immediately on unpair/revoke.

## Licensing &amp; crash reporting

- **Open-source core (`Apache-2.0`) &amp; bundled notices:** Tamok Workspace, Tamok for iPhone, `tamok-host`, `TamokProtocol`, and rosta (`tamok-keeper` / `rosta-attach`) are licensed under **Apache-2.0**. Full third-party licence texts ship in `THIRD-PARTY-NOTICES.txt` and are readable in-app (**Tamok Workspace → Open-Source Licenses…** on macOS and **Settings → About → Open-Source Licenses** on iPhone).
- **Hosted relay separation:** Hardmax AS's optional hosted push relay and notification services live in a separate private proprietary repository (see `README.md`); the Apache-2.0 code interacts with them solely over documented HTTP APIs and works without them.
- **Privacy-first crash reporting:** Crash reporting is off by default and opt-in (**Settings → About → Crash reports** on iPhone, **Settings → General → Crash reports** in Workspace, or `"crashReportingEnabled": true` in `tamok-host`'s `config.json`). When on, reports go to **Sentry EU** with local scrubbing of tokens, API keys, headers, URIs, and user file paths. See the full [Privacy Policy](/privacy).
- **Version checks on iPhone (from 1.0.9):** At most once a day, the app asks Apple's App Store lookup for the newest version and `tamok.dev/ios-version.json` for the oldest one that is still safe. The requests carry nothing about you, your sessions or your machines. Turn them off in **Settings → About → Check for updates**. If a version is no longer safe, it can still read and stop agents, but not write until it is updated.
