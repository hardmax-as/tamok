---
title: Files, Changes, Diff & Pull Requests
description: Review agent edits without leaving Workspace using drag-resizable Files, Changes / Diff, Commit / Push / PR, Pull Request, and Worktree Cleanup inspectors.
section: terminal-review
order: 2
keywords: [diff, changes, files, pull request, commit, push, gh, inspector, worktree cleanup, review]
media: iphone-changes
---

Tamok Workspace ships a drag-resizable right-hand inspector sidebar with three focused views — **Files**, **Changes / Diff**, and **Pull Request** — plus an explicit **Commit, Push &amp; Open PR** action box.

## Resizing &amp; switching inspectors

| Inspector | Shortcut | What it shows |
|---|---|---|
| **Files Inspector** | <kbd>⌘</kbd><kbd>⌥</kbd><kbd>F</kbd> | Worktree file tree with Git status badges (`A`, `M`, `D`), dimmed `.gitignore` files, read-only syntax preview, and quick **View Diff** / **Open in Default Editor** actions. |
| **Changes / Diff Inspector** | <kbd>⌘</kbd><kbd>⌥</kbd><kbd>C</kbd> | Unified syntax-styled diffs across **Working Tree** and **Branch** scopes, inline diff line comments feeding your shared review tray, and the docked Commit/Push/PR box. |
| **Pull Request Inspector** | <kbd>⌘</kbd><kbd>⌥</kbd><kbd>P</kbd> | Opt-in GitHub PR details, author, commit/diff stats, CI check status, and browser links (powered by `gh`). |

- **Drag to resize:** Drag the left divider edge of the inspector to set your comfortable width (double-click the divider to reset to default).
- **Shared remembered width:** Switching across Files, Changes, and Pull Request keeps one consistent width and persists it across Workspace restarts.
- **Default Editor:** Configure **Zed**, **Cursor**, **VS Code**, **Neovim**, **Xcode**, or any installed app in **Settings → General → Default Editor** for the **Open In** toolbar button and Files Inspector.

## Explicit Commit, Push &amp; Open PR

Docked at the bottom of the **Changes** inspector, Workspace's Git actions follow Tamok's safety guarantees strictly:

- **Stage &amp; Commit:** Stage all or review diffs, enter a commit message, and commit while **preserving all repository Git hooks** (Tamok never passes `--no-verify`).
- **Safe Push:** Shows ahead-count badges, pushes with explicit non-force refspecs, refuses mismatched upstreams, and asks for explicit confirmation before pushing to protected default branches (`main` / `master`).
- **Open Pull Request:** Creates a **Draft** or **Ready** Pull Request via `gh pr create`. If GitHub CLI is not signed in yet, clicking **Sign in in Terminal** launches `gh auth login` directly in a visible terminal tab.

## Worktree Storage &amp; Cleanup

Parallel agents accumulate worktree directories, build caches, and `node_modules` quickly. Open **Resources → Worktree Storage &amp; Cleanup** from the bottom status bar (or directly from **Tamok for iPhone**):

- Streams worktrees progressively while measuring disk usage and Git cleanliness concurrently in the background.
- Flags merged branches, stale worktrees, and uncommitted changes clearly before letting you delete anything.
- Removing a repository from the sidebar is always **non-destructive** (it removes only the Workspace entry, never files on disk).
