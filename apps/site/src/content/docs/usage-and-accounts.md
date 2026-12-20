---
title: Usage Quotas & Multi-Account Switching
description: Track live 5-hour and weekly plan limits for Claude, Codex, and Gemini across Mac and iPhone, and launch new terminals under alternate provider accounts without touching global config.
section: agents
order: 2
keywords: [usage, limits, quotas, multi-account, claude, codex, gemini, agy, CLAUDE_CONFIG_DIR, CODEX_HOME]
---

When running several agents in parallel, hitting a 5-hour or weekly quota mid-sprint stalls your flow. Tamok monitors live plan usage across **Claude**, **Codex**, and **Gemini (Antigravity)** on both Mac and iPhone — and lets you route new agent tabs to alternate accounts cleanly.

## Live usage limits on Mac &amp; iPhone

- **Bottom status bar (Workspace):** Compact pills show current utilization for each detected provider and stay visually quiet until a limit climbs into warning (`≥ 75%`, amber) or critical (`≥ 90%`, red) territory.
- **Usage Limits popover:** Click any quota pill to inspect 5-hour rolling windows, weekly reset timers, and stale/reset provider states.
- **Shared host truth:** Workspace merges live loopback `tamok-host` `/plan-usage` readings directly so Mac and iPhone always agree on your exact remaining quota.
- **iPhone notifications:** Enable usage-limit alerts to get notified before a scheduled automation or long session runs into a ceiling.

## Per-terminal multi-account switching

If you hold multiple accounts (for example a personal subscription and a team or client subscription), Tamok supports **scoped multi-account switching** inside the **Usage Limits** popover and the **New Agent** launcher:

| Provider | Scoped environment variable | Global config touched? |
|---|---|:-:|
| **Claude Code** | `CLAUDE_CONFIG_DIR` | Never |
| **Codex** | `CODEX_HOME` | Never |
| **Gemini / Antigravity** | `GEMINI_CLI_HOME` | Never |

### How scoping keeps your setup safe
1. Select an account profile in the **Usage Limits** popover or when launching a new agent tab — each configured profile previews its own live remaining quota before you launch.
2. Tamok injects the provider's directory variable **strictly into the environment of that newly launched terminal tab**.
3. Your default `~/.claude`, `~/.codex`, and existing terminal tabs are **never modified or overwritten**, so work in separate repositories stays cleanly isolated.
