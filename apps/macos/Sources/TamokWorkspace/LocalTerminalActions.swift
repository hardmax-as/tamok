import SwiftUI
import TamokProtocol

func chooseWorkingFolder(_ workspace: Workspace) {
  let panel = NSOpenPanel()
  panel.canChooseFiles = false
  panel.canChooseDirectories = true
  panel.prompt = "Choose Folder"
  guard panel.runModal() == .OK, let url = panel.url else { return }
  let path = LocalRepositories.resolvedPath(url.path)
  workspace.chooseFolder(path)
  workspace.local?.rememberFolder(path)
  Task { await workspace.local?.refresh() }
}

struct LocalTerminalActions: View {
  let workspace: Workspace
  let local: LocalWorkspace
  let shell: LocalShell?
  let focus: () -> Void
  /// Closes the tab that shows `shell`. Offered once the shell has ended.
  var close: (() -> Void)?

  var body: some View {
    VStack(spacing: 12) {
      Text(shell.map(local.title) ?? "Local Terminal").font(.title2)
      let folder = shell?.folder ?? local.folder
      Text(verbatim: folder).foregroundStyle(.secondary).textSelection(.enabled)
        .accessibilityLabel("Working folder")
        .accessibilityValue(Text(verbatim: folder))
        .accessibilityIdentifier("local.workingDirectory")
      if let message = local.backendMessage ?? local.message {
        Text(verbatim: message).frame(maxWidth: 420)
      }
      let ended = shell.map { local.hasEnded($0) || local.agentUnavailable($0) } ?? false
      if let shell, ended {
        Group {
          if shell.agent == nil {
            Text("This terminal has ended. Its shell is no longer running.")
          } else {
            Text("This agent has exited or its original terminal is unavailable. Select its worktree to start another.")
          }
        }
        .frame(maxWidth: 420)
        .accessibilityIdentifier("local.ended")
      }
      HStack {
        if let shell, !ended {
          Button("Resume Terminal") { focus(); local.resume(shell) }
            .disabled(!local.ready || local.backendMessage != nil)
            .accessibilityIdentifier("local.resumeTerminal")
        } else if shell == nil {
          Button("Choose Folder…") { focus(); chooseWorkingFolder(workspace) }
        }
        Button("New Terminal", systemImage: "terminal") { focus(); workspace.newTerminal(in: shell?.folder) }
          .buttonStyle(.borderedProminent)
          .disabled(!local.ready || local.backendMessage != nil)
          .accessibilityIdentifier("local.newTerminal")
        if ended, let close {
          Button("Close Tab") { close() }
            .accessibilityIdentifier("local.closeEndedTab")
        }
      }
      if local.repos.contains(where: { $0.kind == .git }) {
        Button("Worktree Storage & Cleanup…", systemImage: "internaldrive") {
          WorktreeCleanupPresenter.present(for: workspace)
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .accessibilityIdentifier("local.worktreeCleanup")
      }
    }
    .padding()
  }
}
