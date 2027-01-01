---
title: Broadcast, Unified Resume & Model Switching
description: Send one instruction to multiple running agents with Broadcast (⇧⌘B), resume conversations across 5 agents with ⇧⌘R, and switch models or reasoning effort live.
section: agents
order: 3
keywords: [broadcast, message agents, resume, conversations, model switching, reasoning effort, ⇧⌘R, ⇧⌘B]
---

## Broadcast (Message Agents — <kbd>⇧</kbd><kbd>⌘</kbd><kbd>B</kbd>)

When you have several agents working across different worktrees or repositories — for example during a cross-repo refactor, a release freeze, or a quiet-mode request — press <kbd>⇧</kbd><kbd>⌘</kbd><kbd>B</kbd> (or click **Message Agents** in the top bar):

1. Select the exact target sessions from the compact recipient list (grouped by repository/worktree and showing live agent status).
2. Type one prompt or instruction.
3. Click **Send** — Tamok delivers your message explicitly to each selected terminal session using safe bracketed paste.

Broadcast is always user-initiated; Tamok never sends unsolicited prompts to existing sessions.

## Unified Resume Conversation (<kbd>⇧</kbd><kbd>⌘</kbd><kbd>R</kbd>)

Switching machines, rebooting macOS, or migrating from another terminal app should never mean hunting through hidden folders for session UUIDs.

Press <kbd>⇧</kbd><kbd>⌘</kbd><kbd>R</kbd> (or choose **New Agent → Resume Previous…**) to browse past on-disk conversations across all five first-class agents in one searchable sheet:

- **Claude Code** (`claude --resume …`)
- **Codex** (`codex resume …`)
- **Google Antigravity** (`agy --resume …`)
- **OpenCode** (`opencode --session …`)
- **Pi**

You can also search past conversations directly from **Find in Sidebar (<kbd>⇧</kbd><kbd>⌘</kbd><kbd>L</kbd>)** or **Search Past Sessions (<kbd>⇧</kbd><kbd>⌘</kbd><kbd>F</kbd>)**, and resume conversations whose directory lives in a sibling Git worktree right into a fresh persistent rosta tab.

## Live model &amp; reasoning-effort switching

When a writable **Claude Code**, **Codex**, or **Google Antigravity (`agy`)** session is ready at its prompt, you can switch the active model or reasoning effort directly from the session header (on both Mac and iPhone) without restarting the conversation or losing context.

On the iPhone, model and effort are on one page: pick either or both, and one tap sends the model first, then the effort, each confirmed by the agent before the next. When a Claude Code or Codex agent is busy, choose **Switch when this turn ends**: the Mac keeps the switch and types it only once the same agent and conversation are idle with an empty input line. It drops the switch if anything else changed, after 15 minutes, or when you cancel it in the same sheet; the model chip shows it meanwhile. A Claude Code session whose turn has ended while background shells still run counts as ready. Claude Code also saves a model or effort chosen this way as its default for new sessions.
