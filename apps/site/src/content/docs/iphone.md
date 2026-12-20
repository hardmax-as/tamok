---
title: Tamok for iPhone
description: Watch live sessions across multiple Macs and Linux hosts, approve hook-backed prompts, review diffs, speak inline follow-ups, and clean up worktrees from iOS 26+.
section: iphone-remote
order: 1
popular: true
popularDesc: Inbox, Chat, explicit approvals, live Terminal, inline Diff review, voice dictation, and remote cleanup.
keywords: [iphone, ios, mobile, inbox, chat, approvals, voice, dictation, read aloud, tts, swipe, push, live activities]
media: iphone-inbox
---

**Tamok for iPhone** ([App Store](https://apps.apple.com/app/id6840112966), iOS 26+) is a native SwiftUI companion designed for steering real coding sessions when you step away from your desk.

## Live Inbox &amp; Multi-Host Overview

Open Tamok on your iPhone to see every connected Mac and Linux host over your Tailscale network:

- **Status grouping:** Active sessions sort cleanly into **Needs you**, **Working**, **Failed**, and **Idle** — prioritizing active work above idle shells.
- **Browse views:** Switch between **Status**, **Folders**, **Recent**, **Hosts**, and **Agents**.
- **At-a-glance telemetry:** Host battery/AC power, WebSocket latency, live Claude/Codex/Gemini usage quotas, and compact per-card **CPU and RAM** indicators.
- **Swipe &amp; remote management:** Rename any managed rosta session remotely (syncing live back to Workspace), swipe or tap to close managed rosta terminals (guarded by explicit confirmation and active-work checks), and run on-demand **Worktree Storage &amp; Cleanup** from your phone.

## Chat, Tool Calls &amp; Explicit Approvals

Tap any session to inspect its full structured conversation alongside its live terminal:

- **Paginated tool-call groups:** Long coding-agent turns with 100+ tool invocations paginate smoothly inside `LazyVStack` without CPU spikes or scroll jumps.
- **Explicit approval cards &amp; live-terminal verification:** When Claude Code, Codex, or OpenCode requests permission to run a command or edit a file, Tamok displays the complete request before offering **Allow** or **Deny**. Complete terminal-screen prompts can also be approved once after review (or via the live Terminal bottom approval bar, verified against the current screen before writing), while standing "don't ask again" choices and one-tap push approvals remain blocked.
- **Attachments:** Attach photos or screenshots directly from your iPhone — sent privately over your tailnet to your host's attachment folder and passed cleanly to the running agent.

## Live Terminal &amp; Keys Sheet

Switch to the **Terminal** tab on any session to view live VT output:

- **Continuous back-scroll:** Scroll smoothly back through rosta's compressed scrollback history right on your phone.
- **Session-bound Keys sheet:** Send explicit control keys (`Ctrl+C`, `Esc`, `Tab`, `Shift+Tab`, arrow keys, `Enter`) without fighting the iOS software keyboard.
- **Draft preservation:** Switching between Chat, Diff, and Terminal never discards your typed composer draft.

## Inline Diff &amp; PR Review

Open the **Changes** tab to inspect Working Tree and Branch diffs with syntax highlighting, tap any changed line to add an inline review comment into the review tray, and send batched feedback directly back to the running agent or Pull Request.

## Voice Dictation &amp; Read Aloud

- **Inline voice dictation:** Tap the microphone directly in the composer for immediate live transcription with a compact audio waveform — compatible with native iOS dictation and third-party voice keyboards like **Wispr Flow** (preserving focus cleanly).
- **Read Aloud (TTS):** Listen to long agent responses hands-free with persistent playback controls right inside the chat view.

## Push Notifications &amp; Live Activities

- **Direct APNs or Opt-In Push Relay:** Receive instant lock-screen alerts when an agent needs input, fails, finishes, hits a usage limit, or triggers a CI status change.
- **End-to-end encrypted previews:** Optional notification previews are sealed with **ChaChaPoly** between your host and iPhone before touching Hardmax's push relay, and decrypted locally in the iPhone's Notification Service Extension.
- **Live Activities:** Track active coding-agent counts and host connection status directly on the Lock Screen and Dynamic Island.
