import Foundation

/// A per-file action in the Changes inspector. Each one runs only from an explicit click; Discard also
/// requires a confirmation in the UI because it throws away work.
nonisolated enum WorktreeFileAction: String, Equatable, Sendable, CaseIterable {
  case stage
  case unstage
  case discard

  var title: String {
    switch self {
    case .stage: "Stage"
    case .unstage: "Unstage"
    case .discard: "Discard Changes…"
    }
  }

  var systemImage: String {
    switch self {
    case .stage: "plus.circle"
    case .unstage: "minus.circle"
    case .discard: "arrow.uturn.backward.circle"
    }
  }
}

nonisolated enum WorktreeFileActionResult: Equatable, Sendable {
  case success
  case failure(String)
}

/// Argv builders and runner for Stage / Unstage / Discard. Paths are validated relative paths, passed
/// after `--` with `GIT_LITERAL_PATHSPECS=1`, and git runs with hooks disabled (see `WorktreeDiffGit`).
nonisolated enum WorktreeDiffFileActions {
  static func available(for file: WorktreeDiffFile) -> [WorktreeFileAction] {
    var actions: [WorktreeFileAction] = []
    if file.isUnstaged || file.status == .untracked {
      actions.append(.stage)
    }
    if file.isStaged {
      actions.append(.unstage)
    }
    if file.status != .renamed {
      actions.append(.discard)
    }
    return actions
  }

  /// Paths the action touches: both sides of a rename, each one a safe relative path.
  static func paths(for file: WorktreeDiffFile) -> [String]? {
    let paths = [file.originalPath, file.path].compactMap(\.self)
    guard !paths.isEmpty, paths.allSatisfy(WorktreeDiffScrubber.isSafeRelativePath) else { return nil }
    return paths
  }

  /// Git argv attempts in order (the second is a fallback, e.g. for a repository with no commits yet).
  static func commands(_ action: WorktreeFileAction, file: WorktreeDiffFile) -> [[String]]? {
    guard let paths = paths(for: file), available(for: file).contains(action) else { return nil }
    switch action {
    case .stage:
      return [["add", "-A", "--"] + paths]
    case .unstage:
      return [["restore", "--staged", "--"] + paths, ["rm", "--cached", "-q", "--"] + paths]
    case .discard:
      switch file.status {
      case .untracked:
        return [["clean", "-f", "-q", "--"] + paths]
      case .added:
        return [["rm", "-f", "-q", "--"] + paths]
      case .modified, .deleted:
        return [["restore", "--source=HEAD", "--staged", "--worktree", "--"] + paths]
      case .renamed:
        return nil
      }
    }
  }

  @concurrent
  static func run(
    _ action: WorktreeFileAction, file: WorktreeDiffFile, root: String
  ) async -> WorktreeFileActionResult {
    guard let attempts = commands(action, file: file) else {
      return .failure("\(action.title.replacingOccurrences(of: "…", with: "")) is not available for this file.")
    }
    var options = WorktreeDiffGit.RunOptions()
    options.timeout = .seconds(20)
    options.maxBytes = 64 * 1024
    for arguments in attempts where WorktreeDiffGit.run(root: root, arguments: arguments, options: options) != nil {
      return .success
    }
    let name = WorktreeDiffScrubber.scrubSingleLine(file.displayPath, limit: 160)
    switch action {
    case .stage: return .failure("Git could not stage \(name).")
    case .unstage: return .failure("Git could not unstage \(name).")
    case .discard: return .failure("Git could not discard changes in \(name).")
    }
  }
}
