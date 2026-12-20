---
title: Repositories, Worktrees & Sidebar
description: Organize parallel coding agents across Git worktrees, plain folders, branch-prefix groups, live status filters, and opt-in memory badges.
section: workspace
order: 3
keywords: [worktrees, sidebar, git, repositories, folders, filter, search, ram badges, drag reorder]
media: workspace
---

Parallel coding agents work best when each task lives in its own isolated Git worktree so two agents never step on each other's uncommitted files. Tamok Workspace makes Git worktrees and plain folders first-class citizens in a zero-jitter native sidebar.

## Adding repositories and folders

Click the **+** icon at the top of the sidebar (or choose **File → Add Repository or Folder…**) to add any local directory:

- **Git repositories:** Automatically discover all linked Git worktrees and map them under one repository header.
- **Plain folders:** Useful for non-Git workspaces, research notes, or multi-repo parent directories.
- **Pinning &amp; drag reordering:** Pin your daily repositories to the top and drag any repository or folder by its row title to reorder (with 60 Hz edge auto-scrolling in long lists).
- **Custom appearance per repository:** Right-click any repository → **Customize Appearance…** to set a custom display title or accent tint.

## Creating and organizing Git worktrees

Press <kbd>⌘</kbd><kbd>N</kbd> (or click **+** on a repository row) to open **New Worktree…**:

- Searchable base-ref picker with optional remote fetch before branching.
- Interleaved **branch-prefix groups** (`feat/`, `fix/`, `chore/`, `perf/`, etc.) are grouped alphabetically below the default checkout so dozens of active worktrees stay easy to scan.
- Clicking anywhere across a repository or branch-prefix header toggles expand and collapse.

### Repository Settings

Open **⋯ → Repository Settings…** on any repository (or configure defaults globally) to control:

- **Base branch** and **default worktree directory**
- **Ignored &amp; untracked file copying** (for example `.env.local` or local configs) — copied safely with hop-by-hop symlink verification
- **Merge strategy** and non-destructive post-merge cleanup options
- **Git Forge lookups** (opt-in `gh` integration for PR badges and CI checks)
- Copyable `TAMOK_WORKTREE_PATH` and `TAMOK_ROOT_PATH` environment variables

## Live agent indicators &amp; compact status filters

Every repository, worktree, and folder row shows live provider icons for running agents inside its tabs:

- **Working:** Subtle 12 Hz CoreAnimation aurora pulse halo around the agent icon (automatically pauses when occluded, unfocused, or under macOS Reduce Motion).
- **Needs you:** Warm amber waiting ring when an agent is paused on a question or approval prompt.
- **Idle / Done:** Quiet icon with no animation overhead.

Use the compact **Filter** bar below the sidebar search box to narrow large workspaces:

- **Working** vs **Idle** (separate pills so you can isolate actively running agents from parked shells)
- **Active**, **Needs you**, **Open PR**, **Failing CI**, and **Merged**
- Horizontal chip scrolling with subtle edge fades when more filters are visible than fit in one row.

## Sidebar search &amp; opt-in RAM badges

- **Find in Sidebar (<kbd>⇧</kbd><kbd>⌘</kbd><kbd>L</kbd>):** Filters repositories, folders, worktrees, open tabs (jump directly on click), paired remote sessions, and past on-disk conversations across all 5 first-class agents with 1-click resume.
- **Memory Usage Badges (opt-in):** Enable **Settings → General → Memory Usage Badges** (or toggle inside the status-bar **Resources** popover) to display live RAM usage right next to repositories, worktrees, folders, and terminal tabs with zero extra polling.
- **Sidebar Folder Styles:** Choose between **Aurora** (two-tone Tamokdalen vector silhouette, default), **Slate**, or **Monochrome** in **Settings → Appearance → Sidebar Folders**.
