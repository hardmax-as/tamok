import Foundation
import TamokProtocol

/// Creates a new branch without checking out, resetting or modifying the existing checkout.
struct StartWorktrees {
  let runner: any CommandRunner

  static func checkDestination(_ path: String, repo: RepoEntry) throws {
    let url = URL(fileURLWithPath: path)
    let existing = [repo.id] + (repo.worktrees?.map(\.path) ?? [])
    guard path.hasPrefix("/"), !path.contains("\0"), path.count <= WireLimits.maxPathCharacters,
          !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
          !existing
            .contains(where: { URL(fileURLWithPath: $0).resolvingSymlinksInPath() == url.resolvingSymlinksInPath() })
    else { throw WireError(code: .refused, message: "The adapter did not return a new worktree folder.") }
  }

  func validate(repo: RepoEntry, branch: String) async throws {
    guard repo.kind == .git, !branch.isEmpty, branch.utf8.count <= 120,
          branch.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._\/-]*/) != nil,
          !["main", "master", "HEAD"].contains(branch)
    else { throw WireError(code: .refused, message: "Enter a new branch name for this repository.") }
    let check = try await git(repo.id, ["check-ref-format", "--branch", branch])
    guard check.status == 0 else { throw WireError(code: .refused, message: "That branch name is invalid.") }
    let existing = try await git(repo.id, ["show-ref", "--verify", "--quiet", "refs/heads/" + branch])
    guard existing.status == 1 else { throw WireError(
      code: .refused,
      message: "Choose a branch that does not exist yet."
    ) }
    let main = try await git(repo.id, ["symbolic-ref", "--quiet", "refs/remotes/origin/HEAD"])
    let defaultBranch = main.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    guard defaultBranch != "refs/remotes/origin/" + branch else {
      throw WireError(code: .refused, message: "Use a new branch, not the repository's default branch.")
    }
  }

  func create(repo: RepoEntry, branch: String) async throws -> String {
    try await validate(repo: repo, branch: branch)
    // Existing external worktrees establish the user's convention. With none, use a sibling directory.
    let external = repo.worktrees?.first { !$0.isMain && !$0.path.hasPrefix(repo.id + "/") }
    let parent = external.map { URL(fileURLWithPath: $0.path).deletingLastPathComponent() }
      ?? URL(fileURLWithPath: repo.id + "-worktrees")
    let slug = branch.replacingOccurrences(of: "/", with: "-")
    let path = parent.appending(path: slug).path
    guard !FileManager.default.fileExists(atPath: path) else {
      throw WireError(code: .refused, message: "The worktree folder already exists. Choose another branch name.")
    }
    let result = try await git(
      repo.id,
      ["-c", "core.hooksPath=/dev/null", "worktree", "add", "-b", branch, "--", path, "HEAD"]
    )
    guard result.status == 0 else { throw WireError(code: .refused, message: "Git could not create the new worktree.") }
    if AutomationSafety.isSafeAutomationBranch(branch) {
      try await installAutomationPushGuard(repoPath: repo.id, worktreePath: path)
    }
    return path
  }

  /// Installs a worktree-scoped `pre-push` hook that refuses pushes to `main`, `master`, branch deletions,
  /// or any destination ref outside `refs/heads/auto/*` without altering the user's main repo hooks.
  func installAutomationPushGuard(repoPath: String, worktreePath: String) async throws {
    let dirResult = try await git(worktreePath, ["rev-parse", "--git-dir"])
    guard dirResult.status == 0 else {
      throw WireError(code: .refused, message: "Could not locate git metadata for the automation worktree.")
    }
    let rawGitDir = dirResult.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    let gitDirURL = rawGitDir.hasPrefix("/")
      ? URL(fileURLWithPath: rawGitDir)
      : URL(fileURLWithPath: worktreePath).appending(path: rawGitDir)
    let hooksDir = gitDirURL.appending(path: "tamok-auto-hooks")
    let hookFile = hooksDir.appending(path: "pre-push")
    try FileManager.default.createDirectory(at: hooksDir, withIntermediateDirectories: true)
    let script = """
    #!/bin/sh
    # Installed by Tamok for isolated auto/... automation worktrees.
    # Refuses any push outside refs/heads/auto/* and refuses remote ref deletions.
    zero="0000000000000000000000000000000000000000"
    while IFS=' ' read -r local_ref local_sha remote_ref remote_sha; do
      [ -z "$remote_ref" ] && continue
      if [ "$local_sha" = "$zero" ]; then
        echo "Tamok automation guard: refusing remote branch deletion ($remote_ref)." >&2
        exit 1
      fi
      case "$remote_ref" in
        refs/heads/auto/*) ;;
        *)
          echo "Tamok automation guard: refusing push to $remote_ref (only refs/heads/auto/* is permitted)." >&2
          exit 1
          ;;
      esac
    done
    exit 0
    """
    try Data(script.utf8).write(to: hookFile, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hookFile.path)
    _ = try await git(repoPath, ["config", "extensions.worktreeConfig", "true"])
    let cfg = try await git(worktreePath, ["config", "--worktree", "core.hooksPath", hooksDir.path])
    guard cfg.status == 0 else {
      throw WireError(code: .refused, message: "Could not enable the automation pre-push guard.")
    }
  }

  private func git(_ root: String, _ args: [String]) async throws -> CommandResult {
    try await runner.run(CommandRequest(
      "/usr/bin/git", ["-C", root] + args, timeout: .seconds(30), maxOutputBytes: 8192,
      environment: GitEnvironment.make(["GIT_TERMINAL_PROMPT": "0"]), inheritsEnvironment: false
    ))
  }
}
