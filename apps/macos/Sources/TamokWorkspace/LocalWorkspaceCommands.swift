import SwiftUI
import TamokProtocol

/// The focused pane supplies the directory. A host session key never falls back to the sidebar's last folder.
extension Workspace {
  private var commandFolder: String? {
    if let key = selection {
      return localShell(key)?.folder
    }
    return folderContext
  }

  var terminalTabShortcut: KeyboardShortcut? {
    commandFolder == nil ? nil : KeyboardShortcut("t")
  }

  var readerTabShortcut: KeyboardShortcut? {
    commandFolder == nil ? KeyboardShortcut("t") : nil
  }

  static let worktreeShortcut = KeyboardShortcut("n")

  var existingFolder: String? {
    commandFolder.flatMap { LocalRepositories.directoryExists($0) ? $0 : nil }
  }

  /// A reported cwd is a candidate for an explicit Open in action only. The saved checkout still owns the tab.
  var openInFolder: String? {
    if let shell = localShell(selection), let cwd = local?.attachment(for: shell.id)?.signals.directory {
      return cwd
    }
    return existingFolder
  }

  var canStartTerminal: Bool {
    local?.canStart == true && existingFolder != nil
  }

  var canRefresh: Bool {
    commandFolder != nil
  }

  var canCreateWorktree: Bool {
    repository != nil
  }

  private var repository: RepoEntry? {
    existingFolder.flatMap { local?.repository(forCheckout: $0) }
  }

  func addFolder(choose: @MainActor (Workspace) -> Void = chooseWorkingFolder) {
    guard local != nil else { return }
    choose(self)
  }

  func newTerminalTab(launch: @MainActor (Workspace, String) -> Void = { $0.newTerminal(in: $1) }) {
    guard local?.canStart == true, let path = existingFolder else { return }
    launch(self, path)
  }

  func newWorktree(present: (LocalWorktreeDraft) -> Void) {
    guard let repository else { return }
    let resolved = local?.repositorySettings.resolved(for: repository.id) ?? .default
    present(LocalWorktreeDraft(repo: repository, resolvedSettings: resolved))
  }

  func reveal(open: @MainActor (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }) {
    guard let path = existingFolder else { return }
    open(URL(filePath: path))
  }

  func refreshWorktrees() async {
    guard canRefresh else { return }
    await local?.refreshRepositories()
  }
}

struct WorkspaceCommands: Commands {
  var appearance: WorkspaceAppearanceStore?
  @FocusedValue(\.readerWorkspace) private var workspace
  @FocusedValue(\.worktreeDraft) private var draft
  @FocusedValue(\.detachedWindowActions) private var detachedActions
  @FocusedValue(\.workspaceSceneActions) private var sceneActions

  var body: some Commands {
    let items = WorkspaceMenuItems(
      focused: workspace,
      draft: draft,
      detachedActions: detachedActions,
      sceneActions: sceneActions,
      appearance: appearance
    )
    CommandGroup(replacing: .newItem) { items.file }
    CommandGroup(after: .newItem) {
      Divider()
      items.close
    }
    CommandGroup(replacing: .printItem) { items.commandPalette }
    CommandGroup(after: .textEditing) {
      Divider()
      items.find
    }
    CommandGroup(after: .sidebar) {
      Divider()
      items.textSize
    }
    CommandMenu("Terminal") { items.terminal }
    CommandMenu("Worktrees") { items.worktrees }
    CommandMenu("Readers") { items.readers }
  }
}

/// AppKit can deliver a menu action while SwiftUI is withdrawing the focused scene value.
struct WorkspaceMenuItems {
  let focused: Workspace?
  let draft: Binding<LocalWorktreeDraft?>?
  var detachedActions: DetachedWindowActions?
  var sceneActions: WorkspaceSceneActions?
  var appearance: WorkspaceAppearanceStore?
  var resolveTerminal: () -> MacTerminalSurface.KeyboardGrid? = { nil }
  var choose: (Workspace) -> Void = { $0.addFolder() }
  var reveal: (Workspace) -> Void = { $0.reveal() }
  var closeWindow: () -> Void = { NSApp.keyWindow?.performClose(nil) }
  var openIn: (Workspace, OpenInApp, String) -> Void = { $0.open($1, folder: $2) }
  var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }

  var activeSceneWorkspace: Workspace? {
    workspace
  }

  private var workspace: Workspace? {
    guard focused?.showingReaders == true, draft?.wrappedValue == nil else { return nil }
    return focused
  }

  @ViewBuilder var file: some View {
    Button("Add Repository or Folder…") {
      if let workspace {
        choose(workspace)
      }
    }
    .disabled(workspace?.local == nil)
    Button("New Terminal Tab") { workspace?.newTerminalTab() }
      .keyboardShortcut(workspace?.terminalTabShortcut)
      .disabled(workspace?.canStartTerminal != true)
    Button("Resume Conversation…") { workspace?.beginResumingConversation() }
      .keyboardShortcut("r", modifiers: [.command, .shift])
      .disabled(workspace?.local?.canStart != true)
  }

  /// Close Tab does exactly what the tab's close button does: it never ends a shell or agent.
  @ViewBuilder var close: some View {
    Button("Close Tab") {
      if let detachedActions {
        detachedActions.closeTab()
      } else {
        workspace?.requestClose()
      }
    }
    .keyboardShortcut("w")
    .disabled(detachedActions == nil && workspace?.layout.canCloseTab != true)
    Button("Close Window") { closeWindow() }
      .keyboardShortcut("w", modifiers: [.command, .shift])
  }

  private var activeTerminalGrid: MacTerminalSurface.KeyboardGrid? {
    guard workspace != nil || detachedActions != nil else { return nil }
    return resolveTerminal() ?? ActiveTerminalResolver.currentKeyboardGrid(
      workspace: workspace,
      detachedTerminal: detachedActions?.terminal?()
    )
  }

  var activeLocalTerminal: LocalTerminal? {
    activeTerminalGrid as? LocalTerminal
  }

  var resolvedTerminalGrid: MacTerminalSurface.KeyboardGrid? {
    activeTerminalGrid
  }

  @ViewBuilder var worktrees: some View {
    Button("New Worktree…") {
      if let draft {
        workspace?.newWorktree { draft.wrappedValue = $0 }
      }
    }
    .keyboardShortcut(Workspace.worktreeShortcut)
    .disabled(workspace?.canCreateWorktree != true || draft == nil)
    Button("Reveal in Finder") {
      if let workspace {
        reveal(workspace)
      }
    }
    .disabled(workspace?.existingFolder == nil)
    // The title bar's Open In choice, and the pull request the checkout's row shows (TAM-122).
    let app = workspace?.preferredOpenInApp
    Button(app.map { "Open in \($0.name)" } ?? "Open in Editor") {
      if let workspace, let app, let folder = workspace.openInFolder,
         LocalRepositories.directoryExists(folder)
      {
        openIn(workspace, app, folder)
      }
    }
    .keyboardShortcut("o")
    .disabled(app == nil || workspace?.openInFolder == nil)
    let repoCtx = workspace?.selectedWorktreeContext
    let hasRunScript = repoCtx?.repository.flatMap { workspace?.repoScripts.loadedConfig(for: $0)?.config.run } != nil
    Button("Run Repo Script") {
      if let workspace, let ctx = repoCtx, let repoRoot = ctx.repository {
        workspace.repoScripts.request(.run, in: ctx.folder, repoRoot: repoRoot, workspace: workspace)
      }
    }
    .keyboardShortcut("r")
    .disabled(!hasRunScript)
    let canStopRun: Bool = {
      guard let workspace, let ctx = repoCtx else { return false }
      return workspace.repoScripts.canStopRun(in: ctx.folder, workspace: workspace)
    }()
    Button("Stop Repo Script") {
      if let workspace, let ctx = repoCtx {
        workspace.repoScripts.stopRun(in: ctx.folder, workspace: workspace)
      }
    }
    .keyboardShortcut(".")
    .disabled(!canStopRun)
    Button("Open Pull Request") {
      if let url = workspace?.selectedPullRequest {
        openURL(url)
      }
    }
    .disabled(workspace?.selectedPullRequest == nil)
    Button("Refresh Worktrees") {
      if let workspace {
        Task { await workspace.refreshWorktrees() }
      }
    }
    .disabled(workspace?.canRefresh != true)
    Button("Worktree Storage & Cleanup…") {
      if let workspace {
        WorktreeCleanupPresenter.present(for: workspace)
      }
    }
    .disabled(workspace?.local == nil)
    Divider()
    navigation
    Divider()
    // Right-side inspector panels (TAM-240): Files (⌘⌥F), Changes (⌘⌥C), and Pull Request (⌘⌥P).
    Button(workspace?.inspector.panel == .files ? "Hide Files Inspector" : "Files Inspector") {
      workspace?.inspector.toggle(.files)
    }
    .keyboardShortcut("f", modifiers: [.command, .option])
    .disabled(workspace?.local == nil)
    Button(workspace?.inspector.panel == .changes ? "Hide Changes Inspector" : "Changes Inspector") {
      workspace?.inspector.toggle(.changes)
    }
    .keyboardShortcut("c", modifiers: [.command, .option])
    .disabled(workspace?.local == nil)
    Button(workspace?.inspector.panel == .pullRequest ? "Hide Pull Request Inspector" : "Pull Request Inspector") {
      workspace?.inspector.toggle(.pullRequest)
    }
    .keyboardShortcut("p", modifiers: [.command, .option])
    .disabled(workspace?.local == nil)
    Divider()
    // The selected checkout's repository or folder, for keyboard users who cannot drag.
    Button(workspace?.selectedPlaceIsPinned == true ? "Unpin from Top" : "Pin to Top") { workspace?.togglePin() }
      .keyboardShortcut("p", modifiers: [.command, .option, .shift])
      .disabled(workspace?.selectedPlace == nil)
    Button("Move Up in Sidebar") { workspace?.movePlace(by: -1) }
      .keyboardShortcut(.upArrow, modifiers: [.command, .option])
      .disabled(workspace?.canMovePlace(by: -1) != true)
    Button("Move Down in Sidebar") { workspace?.movePlace(by: 1) }
      .keyboardShortcut(.downArrow, modifiers: [.command, .option])
      .disabled(workspace?.canMovePlace(by: 1) != true)
  }

  /// Moves between the sidebar's checkouts and through the places shown before (TAM-111). None of these starts or
  /// types into a session: they change what the main area shows.
  @ViewBuilder var navigation: some View {
    Button("Previous Worktree") { workspace?.selectCheckout(by: -1) }
      .keyboardShortcut(.upArrow, modifiers: [.command, .control])
      .disabled(workspace?.canSelectCheckout(by: -1) != true)
    Button("Next Worktree") { workspace?.selectCheckout(by: 1) }
      .keyboardShortcut(.downArrow, modifiers: [.command, .control])
      .disabled(workspace?.canSelectCheckout(by: 1) != true)
    let checkouts = workspace?.sidebarCheckouts ?? []
    if checkouts.isEmpty {
      // AppKit keeps a submenu's item enabled even when SwiftUI disables it, so an empty list is a plain item.
      Button("Go to Worktree") {}
        .disabled(true)
    } else {
      Menu("Go to Worktree") {
        ForEach(checkouts) { checkout in
          Toggle(checkout.title, isOn: Binding(
            get: { workspace?.folderContext == checkout.path },
            set: { _ in workspace?.chooseFolder(checkout.path) }
          ))
        }
      }
    }
    Button("Back") { workspace?.navigate(back: true) }
      .keyboardShortcut("[")
      .disabled(workspace?.canNavigate(back: true) != true)
    Button("Forward") { workspace?.navigate(back: false) }
      .keyboardShortcut("]")
      .disabled(workspace?.canNavigate(back: false) != true)
  }

  @ViewBuilder var readers: some View {
    Button("New Tab") {
      guard let workspace, workspace.readerTabShortcut != nil else { return }
      workspace.layout.newTab()
    }
    .keyboardShortcut(workspace?.readerTabShortcut)
    .disabled(workspace?.readerTabShortcut == nil)
    Button("Reopen Closed Tab") { workspace?.reopenClosedTab() }
      .keyboardShortcut("t", modifiers: [.command, .shift])
      .disabled(workspace?.canReopenClosedTab != true)
    Button("Next Needs-You Session") { workspace?.jumpToNextNeedsYou() }
      .keyboardShortcut("j", modifiers: [.command, .option])
      .disabled(workspace == nil)
    Button("Split Reader") { workspace?.split() }
      .keyboardShortcut("d")
      .disabled(workspace?.canSplit != true)
    SplitMenuItems(workspace: workspace, includesSplitRight: false, detachedActions: detachedActions)
    Button("Focus Previous Split") { workspace?.layout.focusPreviousSplit() }
      .keyboardShortcut("[", modifiers: [.command, .option])
      .disabled(workspace?.layout.isSplit != true)
    Button("Focus Other Split") { workspace?.layout.focusNextSplit() }
      .keyboardShortcut("]", modifiers: [.command, .option])
      .disabled(workspace?.layout.isSplit != true)
    Divider()
    // Tabs belong to a split. These act on the focused split's tab bar.
    Button("Next Tab") { workspace?.layout.cycle(by: 1) }
      .keyboardShortcut(.tab, modifiers: .control)
      .disabled(tabCount < 2)
    Button("Previous Tab") { workspace?.layout.cycle(by: -1) }
      .keyboardShortcut(.tab, modifiers: [.control, .shift])
      .disabled(tabCount < 2)
    Button("Rename Tab…") { workspace?.beginRenamingTab() }
      .keyboardShortcut("i", modifiers: [.command, .shift])
      .disabled(workspace?.focusedLocalShell == nil)
    Button(sceneActions?.isBroadcastActive == true ? "Close Message Agents" : "Message Agents…") {
      sceneActions?.toggleBroadcast()
    }
    .keyboardShortcut("b", modifiers: [.command, .shift])
    .disabled(sceneActions == nil || workspace == nil)
    // Only for an opened SupaCode tab whose agent conversation a host on this Mac reports (TAM-225).
    Button("Continue in New Terminal…") { workspace?.beginContinuing() }
      .disabled(workspace?.continuableConversation == nil)
    // The focused split's tab bar shows these numbers. Menu items keep them working while a terminal has focus.
    ForEach(1 ... 9, id: \.self) { number in
      Button("Select Tab \(number)") { workspace?.layout.selectTab(number: number) }
        .keyboardShortcut(KeyEquivalent(Character(String(number))))
        .disabled(tabCount < number)
    }
  }

  private var tabCount: Int {
    workspace?.layout.focusedSplit.tabs.count ?? 0
  }
}
