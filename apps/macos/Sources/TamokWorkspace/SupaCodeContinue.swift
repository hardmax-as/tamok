import SwiftUI
import TamokProtocol

/// Continuing an opened SupaCode tab's agent conversation in a new Workspace terminal (TAM-225). Tamok never stops the
/// agent: the user stops it in the old tab and confirms, and Workspace starts the conversation again only while no
/// live session on this Mac still reports it.
extension Workspace {
  /// Sessions the live hosts on this Mac report.
  var localHostSessions: [SessionSummary] {
    localHosts.flatMap { Array($0.store.sessions.values) }
  }

  /// The focused tab's SupaCode session and the conversation a host on this Mac reports for it.
  var continuableConversation: (shell: LocalShell, conversation: SupaCodeConversation)? {
    continuableConversation(for: focusedLocalShell)
  }

  /// Any tab's SupaCode session and continuable conversation, used by the tab context menu.
  func continuableConversation(for pane: WorkspaceLayout
    .Pane) -> (shell: LocalShell, conversation: SupaCodeConversation)?
  {
    continuableConversation(for: localShell(pane.key))
  }

  private func continuableConversation(for shell: LocalShell?)
    -> (shell: LocalShell, conversation: SupaCodeConversation)?
  {
    guard let shell, let name = shell.supaCodeSession,
          let conversation = SupaCodeConversation.reported(for: name, in: localHostSessions) else { return nil }
    return (shell, conversation)
  }

  /// Asks the user to stop the agent in the focused tab first. The conversation and its folder are read now: once the
  /// agent has stopped, its session no longer reports them. A folder outside the tab's worktree is refused at once.
  func beginContinuing() {
    guard let target = continuableConversation else { return }
    beginContinuing(shell: target.shell, conversation: target.conversation)
  }

  func beginContinuing(for pane: WorkspaceLayout.Pane) {
    guard let target = continuableConversation(for: pane) else { return }
    beginContinuing(shell: target.shell, conversation: target.conversation)
  }

  private func beginContinuing(shell: LocalShell, conversation: SupaCodeConversation) {
    guard conversation.folder(inside: shell.supaCodeWorktree, fallback: shell.folder) != nil else {
      tabSheet = .continueRefused(Self.folderRefusal)
      return
    }
    tabSheet = .continueConversation(shell.id, conversation)
  }

  /// The confirmation's continue button. Starts the conversation in a new terminal in its own folder, or explains
  /// why not (`continueRefusal`).
  func confirmContinue() {
    guard case let .continueConversation(id, conversation) = tabSheet else { return }
    tabSheet = nil
    guard let local, let shell = local.sessions.first(where: { $0.id == id }) else { return }
    let startProgram = conversation.agent.startAgent.flatMap {
      LocalAgentProgram($0, directories: local.agentDirectories)
    }
    let geminiScript: String? = conversation.agent == .gemini
      ? QuickAgentProgram(.gemini, directories: local.agentDirectories)
      .flatMap { QuickAgentProgram.execScript(for: $0.executable, arguments: conversation.resumeArguments) }
      : nil
    let installed = conversation.agent == .gemini ? (geminiScript != nil) : (startProgram != nil)
    if let reason = Self.continueRefusal(
      conversation, shell: shell, sessions: localHostSessions, hostConnected: !localHosts.isEmpty,
      installed: installed
    ) {
      tabSheet = .continueRefused(reason)
      return
    }
    guard let folder = conversation.folder(inside: shell.supaCodeWorktree, fallback: shell.folder) else { return }
    let started: LocalShell? = if let startProgram {
      local.start(in: folder, agent: startProgram, resume: conversation)
    } else if let geminiScript {
      local.start(in: folder, script: geminiScript)
    } else {
      nil
    }
    if let started {
      openLocalTab(started)
    }
  }

  nonisolated static let folderRefusal = "The conversation\u{2019}s folder no longer exists or is outside the "
    + "tab\u{2019}s worktree, so Workspace does not continue it."

  /// Why Workspace will not continue the conversation now, or nil. It needs positive evidence from this Mac's host
  /// that the agent stopped: the host lists the tab's own zmx session and that row shows no agent. It also refuses
  /// while any session still reports the conversation, so two copies of it never run, and when the conversation's
  /// folder is gone or outside the tab's worktree.
  static func continueRefusal(
    _ conversation: SupaCodeConversation, shell: LocalShell, sessions: [SessionSummary], hostConnected: Bool,
    installed: Bool
  ) -> String? {
    let name = conversation.agent.displayName
    guard hostConnected else {
      return "This Mac\u{2019}s host is not connected, so Workspace cannot check that the conversation has stopped. "
        + "Connect it, then try again."
    }
    guard let session = shell.supaCodeSession, let row = SupaCodeConversation.row(for: session, in: sessions) else {
      return "This Mac\u{2019}s host does not list the tab\u{2019}s session right now, so Workspace cannot verify that "
        + "\(name) stopped. Try again in a few seconds."
    }
    if StartAgent(rawValue: row.agent) != nil || SupaCodeAgent(rawValue: row.agent) != nil || row
      .agentSessionID != nil
    {
      return "\(name) still runs in this tab. Stop it there first; Tamok never stops an agent. If you just stopped "
        + "it, try again in a few seconds."
    }
    if let copy = conversation.liveCopies(in: sessions).first {
      return "\(name) still runs this conversation in \u{201C}\(copy.title)\u{201D}. Stop it there first."
    }
    guard conversation.folder(inside: shell.supaCodeWorktree, fallback: shell.folder) != nil else {
      return folderRefusal
    }
    return installed ? nil : "\(name) is not installed where Workspace looks for agents."
  }

  var continueRefusal: String? {
    if case let .continueRefused(reason) = tabSheet {
      return reason
    }
    return nil
  }
}

nonisolated extension StartAgent {
  var displayName: String {
    switch self {
    case .claude: "Claude Code"
    case .codex: "Codex"
    case .opencode: "OpenCode"
    case .pi: "Pi"
    }
  }
}

/// The confirmation before continuing, and the reason when Workspace refuses. Cancel is the default.
struct SupaCodeContinueSheet: ViewModifier {
  let workspace: Workspace

  private var pending: (shell: LocalShell, conversation: SupaCodeConversation)? {
    guard case let .continueConversation(id, conversation) = workspace.tabSheet,
          let shell = workspace.local?.sessions.first(where: { $0.id == id }) else { return nil }
    return (shell, conversation)
  }

  /// Dismissing an alert clears only its own sheet, so a refusal set by the confirm button stays shown.
  private func shown(_ isShown: Bool, matches: @escaping (TabSheet?) -> Bool) -> Binding<Bool> {
    Binding(get: { isShown }, set: { stays in
      if !stays, matches(workspace.tabSheet) {
        workspace.tabSheet = nil
      }
    })
  }

  func body(content: Content) -> some View {
    let pending = pending
    let name = pending?.conversation.agent.displayName ?? "the agent"
    let tab = pending.map { workspace.local?.title(for: $0.shell) ?? $0.shell.title } ?? ""
    let folder = pending?.conversation.folder ?? ""
    content
      .alert("Continue in a New Terminal?", isPresented: shown(pending != nil) {
        if case .continueConversation = $0 {
          true
        } else {
          false
        }
      }) {
        Button("It Has Stopped \u{2013} Continue") { workspace.confirmContinue() }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("First stop \(name) in \u{201C}\(tab)\u{201D}. Tamok never stops an agent. Workspace then starts \(name) "
          + "in a new terminal in \(folder), continuing the same conversation.")
      }
      .alert("Cannot Continue Yet", isPresented: shown(workspace.continueRefusal != nil) {
        if case .continueRefused = $0 {
          true
        } else {
          false
        }
      }) {
        Button("OK", role: .cancel) {}
      } message: {
        Text(workspace.continueRefusal ?? "")
      }
  }
}
