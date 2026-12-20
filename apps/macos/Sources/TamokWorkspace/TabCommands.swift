import AppKit
import SwiftUI

// MARK: - Rename a tab, open the checkout in an editor or its pull request (TAM-122)

/// The one tab sheet open at a time: naming a local tab, confirming Close Tab for one that runs work, or opening
/// SupaCode's sessions as tabs (TAM-225).
enum TabSheet: Equatable {
  case rename(UUID)
  case close(UUID)
  case importSupaCode
  /// Continue in a New Terminal?, for a SupaCode tab and the conversation read when the user asked.
  case continueConversation(UUID, SupaCodeConversation)
  case continueRefused(String)
  case resumeConversation
}

extension Workspace {
  /// The tab the Rename Tab sheet names. Setting nil closes only that sheet.
  var renamingTab: UUID? {
    get {
      guard case let .rename(id) = tabSheet else { return nil }
      return id
    }
    set {
      if let newValue {
        tabSheet = .rename(newValue)
      } else if case .rename = tabSheet {
        tabSheet = nil
      }
    }
  }

  /// The tab Close Tab? asks about. Setting nil closes only that sheet.
  var closingTab: UUID? {
    get {
      guard case let .close(id) = tabSheet else { return nil }
      return id
    }
    set {
      if let newValue {
        tabSheet = .close(newValue)
      } else if case .close = tabSheet {
        tabSheet = nil
      }
    }
  }

  /// The focused tab's local session, when it shows one.
  var focusedLocalShell: LocalShell? {
    localShell(layout.focused?.key)
  }

  /// Opens the Rename Tab sheet for the focused local tab.
  func beginRenamingTab() {
    renamingTab = focusedLocalShell?.id
  }

  /// Opens the unified Resume Conversation sheet across Claude, Codex, Gemini, OpenCode, and Pi.
  var resumingConversation: Bool {
    get { tabSheet == .resumeConversation }
    set {
      if newValue {
        tabSheet = .resumeConversation
      } else if tabSheet == .resumeConversation {
        tabSheet = nil
      }
    }
  }

  func beginResumingConversation() {
    resumingConversation = true
  }

  /// Close Tab (⌘W) and a tab's close button. A local tab whose terminal runs work asks first; any other tab
  /// closes at once. Closing only detaches the tab: its shell or agent keeps running in its session.
  func requestClose(_ id: UUID? = nil) {
    guard let pane = id.flatMap({ id in layout.panes.first { $0.id == id } }) ?? layout.focused else { return }
    if hasWork(pane) {
      closingTab = pane.id
    } else {
      let splitID = layout.split(containing: pane.id)?.id
      recordClosedPane(pane, splitID: splitID)
      layout.close(pane.id)
    }
  }

  /// The Close button of the Close Tab? sheet.
  func confirmClose() {
    if let id = closingTab {
      if let pane = layout.panes.first(where: { $0.id == id }) {
        recordClosedPane(pane, splitID: layout.split(containing: id)?.id)
      }
      layout.close(id)
    }
    closingTab = nil
  }

  /// Work in the tab's terminal: an agent, or a foreground job other than the idle shell. A tab without a live
  /// viewer, or a paired session's tab, shows none.
  func hasWork(_ pane: WorkspaceLayout.Pane) -> Bool {
    guard let shell = localShell(pane.key), let terminal = local?.attachment(for: shell.id) else { return false }
    return terminal.titles.hasWork(agent: shell.agent != nil)
  }

  /// The editor or tool the title bar's Open In button uses for the selected folder.
  var preferredOpenInApp: OpenInApp? {
    openIn.preferred(using: defaults)
  }

  func open(_ app: OpenInApp, folder: String) {
    openIn.setPreferred(app.id, defaults: defaults)
    app.open(folder, defaults: defaults) { newTerminal(in: $0, script: OpenInApp.editorScript) }
  }

  /// The pull request the selected checkout's row shows, as its https link.
  var selectedPullRequest: URL? {
    guard let path = folderContext, let repository = local?.repository(forCheckout: path),
          let worktree = repository.worktrees?.first(where: { $0.path == path }) else { return nil }
    let row = WorktreeRow(path: path, branch: worktree.branch, isDefault: worktree.isMain, title: "")
    return pullRequest(for: row, repository: repository.id).flatMap(PullRequestNumber.link)
  }
}

/// Asks before Close Tab detaches a tab whose terminal runs work. Cancel is the default and keeps the tab.
struct CloseTabSheet: ViewModifier {
  let workspace: Workspace

  private var presented: Binding<Bool> {
    Binding(get: { workspace.closingTab != nil }, set: { shown in
      if !shown {
        workspace.closingTab = nil
      }
    })
  }

  func body(content: Content) -> some View {
    content.alert("Close Tab?", isPresented: presented) {
      Button("Cancel", role: .cancel) {}
        .keyboardShortcut(.defaultAction)
      Button("Close", role: .destructive) { workspace.confirmClose() }
    } message: {
      Text("This tab has work that closing would interrupt.")
    }
  }
}

/// Names the focused local tab. The name stays with its session: in the tab, in the sidebar and after the tab is
/// closed and reopened. An empty name uses the folder's name again.
struct RenameTabSheet: ViewModifier {
  let workspace: Workspace
  @State private var name = ""

  private var presented: Binding<Bool> {
    Binding(get: { workspace.renamingTab != nil }, set: { shown in
      if !shown {
        workspace.renamingTab = nil
      }
    })
  }

  func body(content: Content) -> some View {
    content
      .alert("Rename Tab", isPresented: presented) {
        TextField("Name", text: $name)
          .accessibilityIdentifier("tab.renameField")
        Button("Rename") {
          commitRename()
        }
        .keyboardShortcut(.defaultAction)
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("An empty name uses the folder\u{2019}s name.")
      }
      .onChange(of: workspace.renamingTab) { _, id in
        name = workspace.local?.sessions.first { $0.id == id }?.customTitle ?? ""
      }
  }

  private func commitRename() {
    guard let id = workspace.renamingTab else { return }
    let shellName = workspace.local?.sessions.first { $0.id == id }?.name
    workspace.local?.rename(id, to: name)
    guard let shellName else { return }
    let syncedTitle = LocalShell.tabName(name)
    let sessionId = "keeper:\(shellName)"
    for host in workspace.localHosts {
      guard let connection = host.connection else { continue }
      Task { try? await connection.rename(sessionId: sessionId, title: syncedTitle) }
    }
  }
}
