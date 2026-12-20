---
title: Terminal Features & Settings
description: Metal-accelerated terminal rendering, live text-size zoom, regex Find Bar, full OSC protocol support, right-click menus, Finder paste, and Settings → Terminal.
section: terminal-review
order: 1
popular: true
popularDesc: Live text zoom (⌘+/⌘−), Find Bar (⌘F), OSC 8/52/133/7501, Option-as-Meta, and Settings → Terminal.
keywords: [terminal, zoom, find bar, search, osc 8, osc 133, osc 52, option as meta, font, cursor, scrollback, paste]
---

Tamok Workspace renders terminals natively in **Metal** paced with `CVDisplayLink` (on top of SwiftTerm + rosta), combining low-latency typing (`16.8 ms` key-to-glyph p50) with the everyday terminal ergonomics developers expect on macOS.

## Live text-size zoom

Resize terminal and read-only agent reader text on the fly without restarting your session:

- **Zoom In:** <kbd>⌘</kbd><kbd>+</kbd>, <kbd>⌘</kbd><kbd>=</kbd>, or numeric keypad `+`
- **Zoom Out:** <kbd>⌘</kbd><kbd>−</kbd> or numeric keypad `−`
- **Actual Size:** <kbd>⌘</kbd><kbd>0</kbd> (or **View → Actual Size**)
- **Opt-in Trackpad Pinch to Zoom:** Enable in **Settings → Terminal → Pinch to Zoom**.

On local rosta tabs, changing font size automatically recalculates terminal column/row dimensions and sends `TIOCSWINSZ` to the PTY so full-screen TUIs (`vim`, `claude`, `codex`, `htop`) reflow immediately. Zoom also works across remote paired terminals, detached tear-off windows, and read-only agent readers.

## In-terminal Find Bar (<kbd>⌘</kbd><kbd>F</kbd>)

Search live terminal output and scrollback history without detaching remote sessions:

| Action | Shortcut |
|---|---|
| Open Find Bar | <kbd>⌘</kbd><kbd>F</kbd> |
| Find Next / Previous Match | <kbd>⌘</kbd><kbd>G</kbd> / <kbd>⇧</kbd><kbd>⌘</kbd><kbd>G</kbd> |
| Use Selection for Find | <kbd>⌘</kbd><kbd>E</kbd> |
| Close &amp; return focus to terminal | <kbd>Esc</kbd> |

Includes a live match counter (`3 / 42`), plus toggles for **Case-Sensitive**, **Regular Expression**, and **Whole Word** matching.

## Terminal menu &amp; scrollback navigation

- **Clear Scrollback:** <kbd>⌘</kbd><kbd>K</kbd>
- **Reset Terminal:** <kbd>⌥</kbd><kbd>⌘</kbd><kbd>R</kbd> (also available in the right-click context menu)
- **Previous / Next Prompt (OSC 133):** <kbd>⌘</kbd><kbd>↑</kbd> / <kbd>⌘</kbd><kbd>↓</kbd> (automatically falls back to line scrolling in shells without shell integration)
- **Scroll to Top / Bottom:** <kbd>⌘</kbd><kbd>Home</kbd> / <kbd>⌘</kbd><kbd>End</kbd>
- **Page Scrollback:** <kbd>⇧</kbd><kbd>PageUp</kbd>, <kbd>⇧</kbd><kbd>PageDown</kbd>, <kbd>⇧</kbd><kbd>Home</kbd>, <kbd>⇧</kbd><kbd>End</kbd>
- **Auto-scroll on typing:** Typing while scrolled up jumps cleanly back to the active prompt.
- **Selection stability:** Active text selections stay pinned during dynamic in-place TUI redraws (such as coding-agent `loading…` spinners) so highlights never flicker or disappear on mouse-up.

## Supported OSC &amp; keyboard protocols

| Sequence / Protocol | Behavior in Tamok Workspace &amp; rosta |
|---|---|
| **OSC 0 / 2** | Sanitized live tab titles for interactive non-agent commands |
| **OSC 7** | Live working directory tracking — inherited automatically when splitting panes |
| **OSC 8** | Clickable hyperlinks + implicit URL <kbd>⌘</kbd>+Click (strictly `https`, `http`, and `mailto` allowlist) |
| **OSC 10 / 11 &amp; `COLORFGBG`** | Live foreground/background theme syncing across Tamokdalen, Dark, and Light modes |
| **OSC 52** | Clipboard copy integration from remote/nested tools |
| **OSC 133** | Shell prompt markers powering <kbd>⌘</kbd><kbd>↑</kbd> / <kbd>⌘</kbd><kbd>↓</kbd> prompt jumping |
| **OSC 7501** | Explicit program status (`working`, `waiting`, `idle`, `error`) stored directly in rosta |
| **OSC 7577** | Crash-surviving session resume metadata stored in rosta |
| **Kitty &amp; xterm `Shift+Enter`** | Clean multi-line newline input inside Claude Code, Codex, and modern TUIs (`CSI 13;2u` / `CSI 27;2;13~` / `LF`) |

## Native right-click menu, Finder files &amp; screenshots

- **Right-click context menu:** Open Link, Copy Link, Copy, Paste, Select All (<kbd>⌘</kbd><kbd>A</kbd>), Clear Scrollback, Reset Terminal, Split Right, and Split Down — while still respecting SGR mouse-reporting applications.
- **Copy/paste Finder files &amp; screenshots (<kbd>⌘</kbd><kbd>V</kbd>):** Pasting copied Finder files inserts shell-escaped full paths; pasting clipboard screenshots saves the image privately and pastes the attachment path directly into your coding agent prompt. Drag-and-drop from Finder works even onto unfocused windows.

## Settings → Terminal

Open **Settings (<kbd>⌘</kbd><kbd>,</kbd>) → Terminal** to customize:

- **Font Family &amp; Text Size:** Pick from installed macOS monospace fonts (SF Mono, JetBrains Mono, Menlo, Iosevka, etc.) and set your baseline point size.
- **Cursor Style:** **Block**, **Bar**, or **Underline**, plus blink toggle.
- **Option as Meta:** Choose **Off**, **Left Option**, **Right Option**, or **Both** — allowing international keyboard layouts (such as Nordic/European `@`, `{`, `}`, `[`, `]` on Right Option) to coexist seamlessly with `Alt`/`Meta` Emacs and shell shortcuts on Left Option.
- **Scrollback Limit:** Configurable live scrollback buffer from **2,000** up to **100,000** lines (default `10,000`).
- **Clipboard &amp; Gestures:** Opt-in **Copy on Select**, **Trim Trailing Whitespace on Copy**, and **Pinch to Zoom**.
