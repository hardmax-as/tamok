import Foundation
import TamokProtocol

/// Builds the live Command Palette entries from the current workspace, open tabs, checkouts, and actions.
@MainActor
enum CommandPaletteCatalog {
  struct Callbacks {
    let newWorktree: () -> Void
    let openSearch: () -> Void
    let toggleBroadcast: () -> Void
    let focusSidebarSearch: () -> Void
    let openHostSetup: (() -> Void)?
    let openSettings: () -> Void
  }

  static func items(
    workspace: Workspace,
    appearance: WorkspaceAppearanceStore,
    callbacks: Callbacks
  ) -> [CommandPaletteItem] {
    openTabItems(workspace: workspace)
      + folderItems(workspace: workspace)
      + actionItems(workspace: workspace, appearance: appearance, callbacks: callbacks)
  }

  private static func openTabItems(workspace: Workspace) -> [CommandPaletteItem] {
    workspace.layout.panes.compactMap { pane -> CommandPaletteItem? in
      guard let key = pane.key else { return nil }
      let title = workspace.tabTitle(for: pane)
      let subtitle = workspace.tabTooltip(for: pane)
      return CommandPaletteItem(
        id: "tab.\(pane.id.uuidString)",
        kind: .tab,
        title: title,
        subtitle: subtitle,
        systemImage: workspace.localShell(key) != nil ? "terminal" : "desktopcomputer",
        shortcut: nil,
        keywords: ["tab", "session", "switch"],
        perform: { workspace.layout.focus(pane.id) }
      )
    }
  }

  private static func folderItems(workspace: Workspace) -> [CommandPaletteItem] {
    workspace.sidebarCheckouts.map { checkout in
      CommandPaletteItem(
        id: "folder.\(checkout.path)",
        kind: .folder,
        title: checkout.title,
        subtitle: checkout.path,
        systemImage: "folder",
        shortcut: nil,
        keywords: ["repo", "repository", "worktree", "folder"],
        perform: { workspace.chooseFolder(checkout.path) }
      )
    }
  }

  private static func actionItems(
    workspace: Workspace,
    appearance: WorkspaceAppearanceStore,
    callbacks: Callbacks
  ) -> [CommandPaletteItem] {
    sessionCreationActions(workspace: workspace, callbacks: callbacks)
      + CommandPaletteDynamicItems.repoScriptItems(workspace: workspace)
      + searchAndBroadcastActions(callbacks: callbacks)
      + activeTerminalBufferActions(workspace: workspace)
      + splitAndTabActions(workspace: workspace)
      + textSizeActions(appearance: appearance)
      + inspectorAndUtilityActions(workspace: workspace, callbacks: callbacks)
  }
}

private extension CommandPaletteCatalog {
  static func sessionCreationActions(workspace: Workspace, callbacks: Callbacks) -> [CommandPaletteItem] {
    var items: [CommandPaletteItem] = []
    if workspace.canStartTerminal {
      items.append(CommandPaletteItem(
        id: "action.newTerminal", kind: .action, title: "New Terminal Tab",
        subtitle: workspace.existingFolder ?? "Open a terminal in the focused folder",
        systemImage: "plus.rectangle.on.rectangle", shortcut: "⌘T",
        keywords: ["shell", "rosta", "open"],
        perform: { workspace.newTerminalTab() }
      ))
    }
    if workspace.canCreateWorktree {
      items.append(CommandPaletteItem(
        id: "action.newWorktree", kind: .action, title: "New Worktree…",
        subtitle: "Create a Git worktree for the selected repository",
        systemImage: "arrow.triangle.branch", shortcut: "⌘N",
        keywords: ["git", "branch"],
        perform: callbacks.newWorktree
      ))
    }
    if workspace.local?.canStart == true {
      items.append(CommandPaletteItem(
        id: "action.resume", kind: .action, title: "Resume Conversation…",
        subtitle: "Continue a past Claude, Codex, Gemini, OpenCode, or Pi session",
        systemImage: "clock.arrow.circlepath", shortcut: "⇧⌘R",
        keywords: ["claude", "codex", "gemini", "opencode", "pi", "history"],
        perform: { workspace.beginResumingConversation() }
      ))
    }
    return items
  }

  static func searchAndBroadcastActions(callbacks: Callbacks) -> [CommandPaletteItem] {
    [
      CommandPaletteItem(
        id: "action.searchSessions", kind: .action, title: "Search Past Sessions…",
        subtitle: "Search across transcripts and host history",
        systemImage: "magnifyingglass", shortcut: "⇧⌘F",
        keywords: ["find", "transcript"],
        perform: callbacks.openSearch
      ),
      CommandPaletteItem(
        id: "action.findSidebar", kind: .action, title: "Find in Sidebar",
        subtitle: "Filter repositories, worktrees, tabs, and recent sessions",
        systemImage: "sidebar.left", shortcut: "⇧⌘L",
        keywords: ["filter", "repos"],
        perform: callbacks.focusSidebarSearch
      ),
      CommandPaletteItem(
        id: "action.broadcast", kind: .action, title: "Message Agents (Broadcast)",
        subtitle: "Send a prompt to multiple agents at once",
        systemImage: "bubble.left.and.bubble.right", shortcut: "⇧⌘B",
        keywords: ["broadcast", "send", "multi"],
        perform: callbacks.toggleBroadcast
      ),
    ]
  }

  static func activeTerminalBufferActions(workspace: Workspace) -> [CommandPaletteItem] {
    guard let terminal = ActiveTerminalResolver.currentLocalTerminal(workspace: workspace) else { return [] }
    return [
      CommandPaletteItem(
        id: "action.findTerminal", kind: .action, title: "Find in Terminal…",
        subtitle: "Search scrollback and visible output",
        systemImage: "doc.text.magnifyingglass", shortcut: "⌘F",
        keywords: ["search", "grep", "scrollback"],
        perform: { terminal.performTerminalFind(.showFindBar) }
      ),
      CommandPaletteItem(
        id: "action.clearScrollback", kind: .action, title: "Clear Scrollback",
        subtitle: "Discard scrollback history in the focused terminal",
        systemImage: "eraser", shortcut: "⌘K",
        keywords: ["clear", "buffer"],
        perform: { terminal.clearTerminalScrollback(nil) }
      ),
      CommandPaletteItem(
        id: "action.resetTerminal", kind: .action, title: "Reset Terminal",
        subtitle: "Reset terminal emulator modes and redraw",
        systemImage: "arrow.counterclockwise", shortcut: "⌥⌘R",
        keywords: ["ris", "recover", "tui"],
        perform: { terminal.resetTerminalState(nil) }
      ),
    ]
  }

  static func splitAndTabActions(workspace: Workspace) -> [CommandPaletteItem] {
    var items: [CommandPaletteItem] = []
    if workspace.canSplit {
      items.append(contentsOf: [
        CommandPaletteItem(
          id: "action.splitRight", kind: .action, title: "Split Right",
          subtitle: "Open a split pane to the right",
          systemImage: "rectangle.split.2x1", shortcut: "⌘D",
          keywords: ["pane"],
          perform: { workspace.split(.right) }
        ),
        CommandPaletteItem(
          id: "action.splitDown", kind: .action, title: "Split Down",
          subtitle: "Open a split pane below",
          systemImage: "rectangle.split.1x2", shortcut: "⇧⌘D",
          keywords: ["pane"],
          perform: { workspace.split(.down) }
        ),
      ])
    }
    if workspace.canReopenClosedTab {
      items.append(CommandPaletteItem(
        id: "action.reopenClosedTab", kind: .action, title: "Reopen Closed Tab",
        subtitle: "Restore the most recently closed terminal or reader tab",
        systemImage: "arrow.uturn.backward", shortcut: "⇧⌘T",
        keywords: ["undo", "close", "tab", "reopen"],
        perform: { workspace.reopenClosedTab() }
      ))
    }
    items.append(CommandPaletteItem(
      id: "action.nextNeedsYou", kind: .action, title: "Jump to Next Needs-You Session",
      subtitle: "Focus the next agent waiting for approval or input",
      systemImage: "exclamationmark.circle", shortcut: "⌥⌘J",
      keywords: ["attention", "waiting", "permission", "needs"],
      perform: { workspace.jumpToNextNeedsYou() }
    ))
    if let app = workspace.preferredOpenInApp, workspace.openInFolder != nil {
      items.append(CommandPaletteItem(
        id: "action.openInEditor", kind: .action, title: "Open in \(app.name)",
        subtitle: workspace.openInFolder ?? "",
        systemImage: "arrow.up.forward.app", shortcut: "⌘O",
        keywords: ["editor", "ide", app.name.lowercased()],
        perform: { workspace.openFocusedInPreferredEditor() }
      ))
    }
    items.append(contentsOf: closeAndEditTabActions(workspace: workspace))
    return items
  }

  static func closeAndEditTabActions(workspace: Workspace) -> [CommandPaletteItem] {
    var items: [CommandPaletteItem] = []
    if let focused = workspace.layout.focused {
      let splitTabs = workspace.layout.split(containing: focused.id)?.tabs ?? []
      if splitTabs.count > 1 {
        items.append(CommandPaletteItem(
          id: "action.closeOtherTabs", kind: .action, title: "Close Other Tabs",
          subtitle: "Close other idle tabs in this split",
          systemImage: "xmark.square", shortcut: nil,
          keywords: ["close", "clean", "tabs"],
          perform: { workspace.closeOtherTabs(keeping: focused.id) }
        ))
        items.append(CommandPaletteItem(
          id: "action.closeTabsToRight", kind: .action, title: "Close Tabs to the Right",
          subtitle: "Close idle tabs to the right of the focused tab",
          systemImage: "arrow.right.to.line", shortcut: nil,
          keywords: ["close", "right", "tabs"],
          perform: { workspace.closeTabsToRight(of: focused.id) }
        ))
      }
    }
    if workspace.focusedLocalShell != nil {
      items.append(CommandPaletteItem(
        id: "action.renameTab", kind: .action, title: "Rename Tab…",
        subtitle: "Set a custom title for the focused tab",
        systemImage: "pencil", shortcut: "⇧⌘I",
        keywords: ["title"],
        perform: { workspace.beginRenamingTab() }
      ))
    }
    return items
  }

  static func textSizeActions(appearance: WorkspaceAppearanceStore) -> [CommandPaletteItem] {
    [
      CommandPaletteItem(
        id: "action.zoomIn", kind: .action, title: "Make Text Bigger",
        subtitle: "Increase terminal and reader font size (\(Int(appearance.terminalFontSize)) pt)",
        systemImage: "textformat.size.larger", shortcut: "⌘+",
        keywords: ["font", "zoom", "size"],
        perform: { appearance.increaseTerminalFontSize() }
      ),
      CommandPaletteItem(
        id: "action.zoomOut", kind: .action, title: "Make Text Smaller",
        subtitle: "Decrease terminal and reader font size (\(Int(appearance.terminalFontSize)) pt)",
        systemImage: "textformat.size.smaller", shortcut: "⌘−",
        keywords: ["font", "zoom", "size"],
        perform: { appearance.decreaseTerminalFontSize() }
      ),
      CommandPaletteItem(
        id: "action.zoomReset", kind: .action, title: "Actual Size",
        subtitle: "Reset terminal and reader font size to \(Int(WorkspaceAppearanceStore.defaultTerminalFontSize)) pt",
        systemImage: "textformat.size", shortcut: "⌘0",
        keywords: ["font", "zoom", "reset"],
        perform: { appearance.resetTerminalFontSize() }
      ),
    ]
  }

  static func inspectorAndUtilityActions(
    workspace: Workspace,
    callbacks: Callbacks
  ) -> [CommandPaletteItem] {
    var items: [CommandPaletteItem] = []
    if workspace.local != nil {
      items.append(contentsOf: [
        CommandPaletteItem(
          id: "action.inspectorFiles", kind: .action, title: "Toggle Files Inspector",
          subtitle: "Browse worktree files and previews",
          systemImage: "folder", shortcut: "⌘⌥F",
          keywords: ["tree", "preview"],
          perform: { workspace.inspector.toggle(.files) }
        ),
        CommandPaletteItem(
          id: "action.inspectorChanges", kind: .action, title: "Toggle Changes Inspector",
          subtitle: "Inspect git diff, commit, push, and create PR",
          systemImage: "plusminus.circle", shortcut: "⌘⌥C",
          keywords: ["diff", "git", "commit"],
          perform: { workspace.inspector.toggle(.changes) }
        ),
        CommandPaletteItem(
          id: "action.inspectorPR", kind: .action, title: "Toggle Pull Request Inspector",
          subtitle: "View PR status, checks, and comments",
          systemImage: "arrow.triangle.pull", shortcut: "⌘⌥P",
          keywords: ["github", "checks"],
          perform: { workspace.inspector.toggle(.pullRequest) }
        ),
        CommandPaletteItem(
          id: "action.cleanup", kind: .action, title: "Worktree Storage & Cleanup…",
          subtitle: "Inspect disk usage and remove merged worktrees",
          systemImage: "internaldrive", shortcut: nil,
          keywords: ["disk", "prune", "clean"],
          perform: { WorktreeCleanupPresenter.present(for: workspace) }
        ),
      ])
    }
    if let openHostSetup = callbacks.openHostSetup {
      items.append(CommandPaletteItem(
        id: "action.pairPhone", kind: .action, title: "Pair iPhone (QR) / Local Host Setup…",
        subtitle: "Configure Tailscale, QR pairing, and Keep Awake",
        systemImage: "qrcode", shortcut: nil,
        keywords: ["tailscale", "mobile", "iphone", "host"],
        perform: openHostSetup
      ))
    }
    items.append(CommandPaletteItem(
      id: "action.settings", kind: .action, title: "Settings…",
      subtitle: "Appearance, Terminal, General, and Integrations",
      systemImage: "gearshape", shortcut: "⌘,",
      keywords: ["preferences", "font", "cursor", "meta", "scrollback"],
      perform: callbacks.openSettings
    ))
    return items
  }
}
