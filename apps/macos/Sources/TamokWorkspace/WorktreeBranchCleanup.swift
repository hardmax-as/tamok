import Foundation

/// Safe, explicit opt-in local branch deletion companion to `WorktreeStorageScanner.removeWorktree`.
nonisolated enum WorktreeBranchCleanup {
  static let protectedBranches: Set<String> = ["main", "master", "HEAD"]

  static func canDeleteLocalBranch(_ branch: String?) -> Bool {
    guard let branch = branch?.trimmingCharacters(in: .whitespacesAndNewlines),
          !branch.isEmpty,
          !branch.hasPrefix("-"),
          !protectedBranches.contains(branch)
    else { return false }
    return true
  }

  /// Deletes a non-protected local Git branch via `git branch -d` (or `-D` when `force` is explicitly confirmed).
  /// Returns `nil` on success, or a user-facing notice when Git refuses to delete an unmerged branch.
  @concurrent static func deleteLocalBranch(
    named branch: String,
    in repositoryRoot: String,
    force: Bool,
    timeout: TimeInterval = 10
  ) async -> String? {
    guard canDeleteLocalBranch(branch) else { return nil }
    let flag = force ? "-D" : "-d"
    let args = WorktreeStorageScanner.gitArguments(in: repositoryRoot) + ["branch", flag, "--", branch]
    let result = WorktreeStorageScanner.runBoundedCommand(executable: "/usr/bin/git", args: args, timeout: timeout)
    guard result.status != 0 else { return nil }
    let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
    return detail.isEmpty
      ? "Worktree removed, but local branch “\(branch)” was kept."
      : "Worktree removed, but local branch “\(branch)” was kept: \(detail)"
  }
}
