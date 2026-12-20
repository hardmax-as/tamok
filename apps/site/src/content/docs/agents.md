---
title: Supported Coding Agents
description: First-class integration for Claude Code, Codex, Google Antigravity (agy), OpenCode, and Pi — plus automatic recognition for 25 additional agent CLIs.
section: agents
order: 1
popular: true
popularDesc: First-class support for 5 coding agents, 25+ recognized CLIs, hooks, and live model switching.
keywords: [claude code, codex, gemini, antigravity, agy, opencode, pi, aider, goose, hooks, agents]
---

Tamok is **agent-agnostic by design**. Every agent adapter sits behind one interface with isolated parsers and fixtures so you can switch models or run multiple different coding agents side by side without changing your setup.

## First-class agents (5)

| Agent | Live status &amp; icons | Structured Chat &amp; Tool Calls | Official Approvals | Live Usage Quotas | Unified Resume (`⇧⌘R`) | Live Model / Effort Switch |
|---|:-:|:-:|:-:|:-:|:-:|:-:|
| **Claude Code** (`claude`) | Yes | Yes | Yes (Hooks) | Yes | Yes | Yes |
| **Codex** (`codex`) | Yes | Yes | Yes (Hooks) | Yes | Yes | Yes |
| **Google Antigravity** (`agy` / Gemini) | Yes | Yes | Guided | Yes | Yes | Yes |
| **OpenCode** (`opencode` 2.x) | Yes | Yes | Yes (TOCTOU-verified) | — | Yes (`--session`) | — |
| **Pi** (`pi` 1.10+) | Yes | Yes | Guided | — | Yes | — |

### Non-destructive coexistence
Tamok **never** hijacks or redirects `~/.claude`, `CLAUDE_CONFIG_DIR`, `~/.codex`, or `CODEX_HOME`. Any hooks Tamok installs for Claude Code or Codex are strictly additive, backed up before editing, previewed as a full diff, and cleanly removable.

## Additional recognized CLIs (25+)

Tamok automatically recognizes 25 additional CLI coding tools by process identity across Workspace tabs, sidebar badges, and `tamok-host` discovery — including **Aider**, **Goose**, **Cline**, **Cursor CLI**, **Windsurf CLI**, **Amazon Q / Kiro**, **Amp**, **Roo**, **Continue**, and more. Even without a dedicated transcript parser, running them inside rosta gives you session persistence, live terminal viewing on iPhone, and explicit terminal steering.

## Quick Agent Launchers &amp; CLI management

- **Top-bar Quick Launchers:** Workspace detects which agent CLIs are installed on your Mac and exposes one-click launcher buttons right in the top bar for the active folder or worktree.
- **CLI Tools &amp; Updates popover:** Click the **CLIs** indicator in the bottom status bar to see installed versions, run **Update All**, or run **Install Missing** sequentially inside a single visible terminal tab (never silently in the background).

## Official signals first, screen parsing second

Tamok always prefers structured official signals over fragile screen scraping:

<div class="code-tabs" data-code-tabs data-sync-key="agent-signals">
  <div class="code-tabs-bar" role="tablist" aria-label="Agent signal channels">
    <button type="button" role="tab" data-tab="claude" aria-selected="true">Claude Code</button>
    <button type="button" role="tab" data-tab="codex" aria-selected="false">Codex</button>
    <button type="button" role="tab" data-tab="opencode" aria-selected="false">OpenCode</button>
    <button type="button" role="tab" data-tab="osc" aria-selected="false">OSC 7501 / 7577</button>
  </div>
  <div class="code-tabs-panel" role="tabpanel" data-tab="claude">
    <div class="code-tabs-panel-text">
      <p>Uses official Claude Code hooks (<code>PermissionRequest</code>, <code>Stop</code>, <code>Notification</code>, session lifecycle) delivered to <code>tamok-host</code>'s authenticated local Unix socket, paired with bounded JSONL transcript reading for structured Chat and paginated tool-call cards. Default <code>PermissionRequest</code> hold windows extend to 540 s so you have plenty of time to review and tap Allow from iPhone.</p>
    </div>
  </div>
  <div class="code-tabs-panel" role="tabpanel" data-tab="codex" hidden>
    <div class="code-tabs-panel-text">
      <p>Reads Codex rollout logs and session index files alongside official hook events, surfacing live reasoning effort, model identity, 5-hour/weekly quotas, and structured approvals without modifying your global Codex configuration.</p>
    </div>
  </div>
  <div class="code-tabs-panel" role="tabpanel" data-tab="opencode" hidden>
    <div class="code-tabs-panel-text">
      <p>Connects directly to OpenCode 2.x's session metadata and server endpoints for interactive prompts, Ctrl-C / Escape interrupts, TOCTOU-verified permission approvals, and <code>--session</code> conversation resume.</p>
    </div>
  </div>
  <div class="code-tabs-panel" role="tabpanel" data-tab="osc" hidden>
    <div class="code-tabs-panel-text">
      <p>Any CLI tool or shell can emit <strong>OSC 7501</strong> (explicit program status: working, waiting, idle, error) and <strong>OSC 7577</strong> (crash-surviving resume metadata) directly into a rosta terminal. rosta parses and stores these states natively in the keeper.</p>
    </div>
  </div>
</div>
