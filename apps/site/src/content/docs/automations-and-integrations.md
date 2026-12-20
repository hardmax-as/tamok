---
title: Automations, Keep Awake & Integrations
description: Run local-first scheduled automations in isolated auto/* worktrees, configure Keep Awake modes safely on laptops, and optionally integrate Njunis time capture.
section: iphone-remote
order: 4
keywords: [automations, cron, schedule, pr watcher, keep awake, caffeinate, sleep, njunis, integrations]
---

## Local-first Automations &amp; PR / CI Watchers

Tamok never writes into an *existing* session without an explicit tap. However, you can create explicit **local-first automations** (scheduled jobs or optional PR/CI watchers) that start *new* sessions on your Mac with strict blast-radius guarantees:

- **Dedicated `auto/...` worktrees:** Every automated run starts inside its own fresh Git worktree and branch — never modifying your active checkout.
- **Worktree-local `pre-push` guard:** Automatically blocks pushes to `main`, `master`, or any non-`auto/*` branch. At most, an automation can open a Draft Pull Request; merging, deleting, and pushing to `main` always require an explicit tap.
- **Trusted author &amp; fork filter:** Optional PR comment watchers automatically ignore fork pull requests and comments from untrusted authors (accepting only `OWNER`, `MEMBER`, and `COLLABORATOR`).
- **Quota guard &amp; audit log:** Pauses scheduled runs when plan quotas cross your threshold and records an explicit local audit log.

Configure automations from **Local Host Setup → Automations…** on macOS or in **Host Settings** on iPhone.

## Keep Awake (`Off` / `While Working` / `Always`)

Long coding-agent runs stop if macOS enters idle sleep while you walk away from your desk. Control power assertions directly from the coffee-cup pill in the bottom status bar or **Local Host Setup…**:

| Mode | What it does | Display &amp; clamshell behavior |
|---|---|---|
| **Off** | Tamok holds no power assertions. | Normal macOS sleep rules apply. |
| **While Working** *(recommended)* | Holds a system idle-sleep assertion (`PreventUserIdleSystemSleep`) **only while at least one coding agent is actively working**, releasing it automatically once all agents are idle. | Your screen can still lock and turn off to save battery while agents keep working. |
| **Always** | Holds a system idle-sleep assertion continuously while Workspace / `tamok-host` is running. | Your display can still lock and sleep, keeping your Mac awake on a desk. |

<div class="doc-callout" data-tone="note">
  <p class="doc-callout-title">Laptop lid closed (clamshell mode)</p>
  <p>Standard macOS user-space idle assertions (like <code>caffeinate -i</code> and Tamok's <strong>While Working</strong> / <strong>Always</strong>) keep your Mac running with a locked or sleeping screen while the lid is open. Closing a MacBook lid without external display + power still triggers hardware clamshell sleep by macOS design — protecting your laptop from overheating inside a backpack.</p>
</div>

Tamok also detects external macOS Keep Awake assertions (such as manual `caffeinate` or Amphetamine) via read-only native IOKit calls without spawning subprocesses.

## Optional Njunis Integration

If you bill coding-agent work to clients, Tamok includes an optional, completely skippable **Njunis** integration available in first-run onboarding and **Settings (<kbd>⌘</kbd><kbd>,</kbd>) → Integrations** (plus iPhone Settings):

- **Verified 1-tap install:** Downloads and verifies Njunis against `releases.njunis.app/latest.json` (SHA-256, Apple Developer ID `QS22KUQ4QT`, and notarization check via `tamok-host`).
- **Live local status:** Launches `njunis://setup-capture` and polls loopback `/healthz` strictly on `127.0.0.1` — zero data leaves your machine unless you opt in.
