---
title: Command Palette, Status Bar & Appearance
description: Jump anywhere with Command Palette (⌘P), customize the Hairline Flat bottom status bar, and configure Tamokdalen, Dark, Light, and System themes.
section: workspace
order: 5
keywords: [command palette, quick switcher, status bar, appearance, tamokdalen, liquid glass, theme]
---

Tamok Workspace is built to keep your hands on the keyboard while keeping key operational signals — quotas, listening dev ports, system resources, and CLI versions — one glance away.

## Command Palette &amp; Quick Switcher

Press <kbd>⌘</kbd><kbd>P</kbd> or <kbd>⇧</kbd><kbd>⌘</kbd><kbd>P</kbd> from anywhere in Workspace to open the fuzzy **Command Palette**:

- **Open tabs:** Jump straight to any running agent or shell across all repositories and worktrees.
- **Repositories &amp; worktrees:** Switch folders without touching the sidebar.
- **Workspace commands:** Trigger splits, tear-off windows, Broadcast, Resume Conversation, Local Host Setup, Find Bar, Terminal Zoom, and Inspectors directly by name.

## Bottom status bar

The customizable **Hairline Flat** (26 pt matte bar harmonized seamlessly with the sidebar corner) or **Frosted Pills** bottom status bar keeps high-signal live telemetry unobtrusive until something needs attention:

- **Usage Limits:** Live 5-hour and weekly quotas for **Claude**, **Codex**, and **Gemini**, turning warm amber at `≥ 75%` and red at `≥ 90%`. Click to inspect every provider and switch accounts.
- **Keep Awake:** Toggle **Off**, **While Working**, or **Always**, plus read-only native IOKit detection of external assertions like `caffeinate` or Amphetamine.
- **Resources &amp; Worktree Cleanup:** Inspect live CPU/RAM usage, toggle opt-in sidebar RAM badges, and open **Worktree Storage &amp; Cleanup** to reclaim disk space safely.
- **Listening Ports:** Auto-detects local and remote dev-server ports (filtering out internal agent and ephemeral OS ports) with explicit click-to-tunnel forwarding for remote hosts.
- **CLI Tools &amp; Updates:** Displays bundled rosta version and installed agent CLI versions with one-click **Update All** and **Install Missing** actions running visibly in a single terminal tab.

Right-click the status bar (or visit **Settings → Appearance**) to switch between **Hairline Flat** and **Frosted Pills** or toggle individual bar widgets on and off.

## Themes, Backdrops &amp; Liquid Glass

Open **Settings (<kbd>⌘</kbd><kbd>,</kbd>) → Appearance** to personalize Tamok Workspace:

- **Backdrop:**
  - **System** *(automatic)* — follows macOS Light/Dark switching automatically, letting you pick **Tamokdalen** *(default)* or **Dark** as your System Dark style.
  - **Tamokdalen** — deep fjord-night backdrop with subtle northern-lights accents.
  - **Dark** — neutral dark slate across chrome and status bar.
  - **Light** — high-contrast daylight mode with synced AppKit popovers and WCAG AA terminal palettes.
- **Liquid Glass Style:** Choose from five zero-fps cached styles (**Subtle Step** default, **Monolith Glass**, **Aurora Veil**, **Aurora Crown**, **Reeded Aurora Glass**).
- **Dynamic Terminal Contrast:** Curated 16-color ANSI palettes per backdrop with **WCAG AA** default contrast (plus **Off**, **Auto**, and **High** presets) and live `OSC 10`/`11` + `COLORFGBG` theme syncing into running terminals.
- **Sidebar Folders:** Pick **Aurora**, **Slate**, or **Monochrome** folder icons.
