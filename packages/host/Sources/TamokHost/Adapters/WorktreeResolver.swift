import Foundation

/// Maps a cwd to its main repository root and current branch. Linked worktrees — Claude Code's
/// `<repo>/.claude/worktrees/agent-*` and SupaCode's `~/.supacode/repos/<repo>/<slug>` — collapse to
/// the main repo through `--git-common-dir`. Repo roots are cached for good; branches for 15 s.
public actor WorktreeResolver {
  public struct Resolution: Equatable, Sendable {
    public var repoRoot: String?
    public var branch: String?
  }

  private let runner: any CommandRunner
  private let git: String
  private let branchTTL: TimeInterval
  private var roots: [String: String] = [:]
  private var branches: [String: (value: String?, expires: Date)] = [:]

  public init(runner: any CommandRunner, git: String = "/usr/bin/git", branchTTL: TimeInterval = 15) {
    self.runner = runner
    self.git = git
    self.branchTTL = branchTTL
  }

  public func resolve(cwd: String) async -> Resolution {
    guard cwd.hasPrefix("/") else { return Resolution() }
    let root = await repoRoot(cwd: cwd)
    guard root != nil else { return Resolution() }
    return await Resolution(repoRoot: root, branch: branch(cwd: cwd))
  }

  /// Main repo root, or nil when the cwd is not in a git repository (or git cannot tell).
  public func repoRoot(cwd: String) async -> String? {
    if let cached = roots[cwd] {
      return cached
    }
    let output = await runGit(cwd, ["rev-parse", "--path-format=absolute", "--show-toplevel", "--git-common-dir"])
    guard let output, let root = Self.mainRepo(gitOutput: output) else {
      // Not cached: a failed probe (deleted worktree, git busy) must not stick.
      return Self.strippedWorktree(cwd)
    }
    roots[cwd] = root
    return root
  }

  public func branch(cwd: String) async -> String? {
    if let cached = branches[cwd], cached.expires > Date() {
      return cached.value
    }
    let output = await runGit(cwd, ["rev-parse", "--abbrev-ref", "HEAD"])
    let trimmed = output?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let value = trimmed.isEmpty || trimmed == "HEAD" ? nil : trimmed
    branches[cwd] = (value, Date().addingTimeInterval(branchTTL))
    if branches.count > 512 {
      branches.removeAll()
    }
    return value
  }

  private func runGit(_ cwd: String, _ arguments: [String]) async -> String? {
    let request = CommandRequest(
      git, ["-C", cwd] + arguments,
      timeout: .seconds(2),
      maxOutputBytes: 64 * 1024,
      environment: GitEnvironment.make(["GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0"]),
      inheritsEnvironment: false
    )
    guard let result = try? await runner.run(request), result.status == 0 else { return nil }
    return result.stdoutString
  }

  /// `--show-toplevel` then `--git-common-dir`: a linked worktree's common dir is `<main>/.git`,
  /// whose parent is the main repo. Submodules (`…/.git/modules/x`) keep their own toplevel.
  static func mainRepo(gitOutput: String) -> String? {
    let lines = gitOutput.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    guard let top = lines.first, !top.isEmpty else { return nil }
    if lines.count > 1 {
      let common = lines[1] as NSString
      if common.lastPathComponent == ".git" {
        let main = common.deletingLastPathComponent
        if !main.isEmpty, main != top {
          return main
        }
      }
    }
    return top
  }

  /// Fallback when git fails: a deleted Claude Code worktree still names its repo in the path.
  static func strippedWorktree(_ path: String) -> String? {
    if let range = path.range(of: "/.claude/worktrees/"), range.lowerBound > path.startIndex {
      return String(path[..<range.lowerBound])
    }
    return nil
  }
}
