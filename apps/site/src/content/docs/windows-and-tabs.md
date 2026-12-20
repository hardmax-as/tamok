---
title: Tabs, Splits & Detached Windows
description: Arrange terminal tabs, split panes side by side, zoom splits, and tear off any live terminal tab into its own native macOS window without reconnecting.
section: workspace
order: 4
keywords: [tabs, splits, tear-off, detached windows, multi-window, drag, reorder, cmd+w]
---

Each repository, worktree, or folder in Tamok Workspace owns its own set of persistent terminal tabs and split layouts.

## Working with tabs

- **New Terminal Tab (<kbd>⌘</kbd><kbd>T</kbd>):** Opens a new rosta tab in the focused folder or worktree.
- **Switch tabs quickly:** Hold <kbd>⌘</kbd> to see `⌘1`–`⌘9` badges directly on the tab strip, or cycle with <kbd>⌃</kbd><kbd>Tab</kbd> / <kbd>⇧</kbd><kbd>⌃</kbd><kbd>Tab</kbd> and <kbd>⇧</kbd><kbd>⌘</kbd><kbd>[</kbd> / <kbd>⇧</kbd><kbd>⌘</kbd><kbd>]</kbd>.
- **Drag-and-drop reordering:** Drag any tab to reorder it within a split or drop it into a sibling split pane — live terminals stay attached and `⌘1`–`⌘9` numbers update automatically.
- **Rename Tab (<kbd>⇧</kbd><kbd>⌘</kbd><kbd>I</kbd>):** Give any terminal or coding agent a custom title. Custom titles on rosta tabs sync immediately to paired iPhones (and can also be renamed remotely from iPhone).
- **Close Tab (<kbd>⌘</kbd><kbd>W</kbd>):** Closes only the active terminal tab — never the whole Workspace window. Prompts for confirmation if an agent or active command is running.

<div class="doc-callout" data-tone="tip">
  <p class="doc-callout-title">Readable tab titles</p>
  <p>Terminal tabs enforce a generous minimum strip width (168 pt) so conversation names and agent badges stay readable instead of collapsing into cryptic 3-letter stubs, scrolling the active tab into view automatically.</p>
</div>

## Split panes

Split any workspace folder horizontally or vertically to run an agent alongside a test runner, logs, or a second agent:

| Action | Shortcut |
|---|---|
| Split Right | <kbd>⌘</kbd><kbd>D</kbd> |
| Split Down | <kbd>⇧</kbd><kbd>⌘</kbd><kbd>D</kbd> |
| Focus Previous / Other Split | <kbd>⌥</kbd><kbd>⌘</kbd><kbd>[</kbd> / <kbd>⌥</kbd><kbd>⌘</kbd><kbd>]</kbd> |
| Toggle Split Zoom (temporarily maximize focused split) | <kbd>⇧</kbd><kbd>⌘</kbd><kbd>Return</kbd> |

When you split an active terminal, Tamok inherits the live working directory reported via **OSC 7** so the new pane opens right where your shell currently is.

## Tear-off detached windows

Need to keep one agent or log stream visible on a secondary monitor while browsing other repositories in the main Workspace window?

- **Drag to detach:** Grab any local or paired tab and drag it outside the Workspace window (or below the tab bar when maximized).
- **Keyboard shortcut:** Press <kbd>⇧</kbd><kbd>⌘</kbd><kbd>M</kbd> (**Window → Move Tab to New Window**).

### Zero reconnect, zero lost work
- Detaching reparents the exact live `LocalTerminal` view and rosta socket attachment into a lightweight native macOS window — there is no reconnect, flicker, or interrupted agent output.
- Full terminal capabilities work inside detached windows, including live text-size zoom (<kbd>⌘</kbd><kbd>+</kbd> / <kbd>⌘</kbd><kbd>−</kbd> / <kbd>⌘</kbd><kbd>0</kbd>), Find Bar (<kbd>⌘</kbd><kbd>F</kbd>), and right-click menus.
- Closing a detached window automatically **docks the tab back into its home folder** instead of killing the process.
- Detached windows are preserved across Workspace quits and Sparkle updates.
