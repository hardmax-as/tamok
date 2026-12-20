import Foundation

extension Workspace {
  /// `split` names the split whose + button started the terminal. Without it the focused split opens it.
  func newTerminal(in folder: String? = nil, script: String? = nil, split: UUID? = nil) {
    guard let shell = local?.start(in: folder, script: script) else { return }
    openLocalTab(shell, in: split)
  }

  /// A local terminal splits into a new shell in the same folder, so each split shows its own live
  /// terminal. A paired reader splits into a second reader of the same session.
  var canSplit: Bool {
    guard layout.canSplit else { return false }
    guard let shell = localShell(selection) else { return true }
    return local?.canStart == true && LocalRepositories.directoryExists(splitFolder(for: shell))
  }

  func split(_ edge: WorkspaceLayout.SplitEdge = .right) {
    guard canSplit else { return }
    guard let shell = localShell(selection) else {
      layout.split(edge)
      return
    }
    guard let started = local?.start(in: splitFolder(for: shell)) else { return }
    var next = layout
    next.split(edge, key: Self.key(for: started.id))
    layout = next
  }

  private func splitFolder(for shell: LocalShell) -> String {
    if let live = local?.workingDirectory(for: shell), LocalRepositories.directoryExists(live) {
      return live
    }
    return shell.folder
  }
}
