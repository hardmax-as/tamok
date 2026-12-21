import Foundation
import TamokProtocol

/// The Changes tab and commit box on the host (TAM-23). Finds the session's worktree from the session's own
/// cwd (never from anything the client sends), then reads it or, after a tap, commits and pushes there.
public struct ChangesService: Sendable {
  public static let notAWorktree = WireError(
    code: .notSupported,
    message: "This session's folder is not a git worktree."
  )

  let runner: any CommandRunner
  let git: String
  let pullRequests: PullRequestDetailCache?
  /// Fixture mode maps fixture sessions to throwaway repos (`FixtureChanges`); nil everywhere else.
  let rootOverride: @Sendable (String) -> String?
  let now: @Sendable () -> Date
  /// Every git call's complete environment, built once from the host's (`GitEnvironment`).
  let gitEnvironment: [String: String]
  /// How long one read-only git command may take: `GitCommand.readTimeout` unless fixture mode asks for more.
  let gitReadLimit: Duration

  public init(
    runner: any CommandRunner = ProcessCommandRunner(),
    git: String = "/usr/bin/git",
    pullRequests: PullRequestDetailCache? = nil,
    rootOverride: @escaping @Sendable (String) -> String? = { _ in nil },
    now: @escaping @Sendable () -> Date = { Date() },
    hostEnvironment: [String: String] = ProcessInfo.processInfo.environment,
    gitReadLimit: Duration = .seconds(5)
  ) {
    self.gitReadLimit = gitReadLimit
    self.runner = runner
    self.git = git
    self.pullRequests = pullRequests
    self.rootOverride = rootOverride
    self.now = now
    gitEnvironment = GitEnvironment.make(GitCommand.controls, host: hostEnvironment)
  }

  /// Orca rows carry only exact catalog matches. Reject a moved checkout or replacement symlink.
  func worktreeRoot(for session: SessionSummary) async -> String? {
    if let root = rootOverride(session.id) {
      return root
    }
    guard let cwd = session.cwd, cwd.hasPrefix("/") else { return nil }
    if session.source == "orca", FileAccessPolicy.realPath(cwd) != cwd {
      return nil
    }
    let root = await GitCommand.worktreeRoot(cwd: cwd, runner: runner, git: git, environment: gitEnvironment)
    if session.source == "orca", root != cwd {
      return nil
    }
    return root
  }

  func reader(for session: SessionSummary) async throws -> WorktreeReader {
    guard !session.isStoredPiHistory, let root = await worktreeRoot(for: session) else { throw Self.notAWorktree }
    var command = GitCommand(runner: runner, git: git, root: root, environment: gitEnvironment)
    command.readLimit = gitReadLimit
    return WorktreeReader(git: command)
  }

  /// Branch, ahead/behind, files and the branch's pull request. The PR fetch starts at once with the branch the
  /// session reported and is redone only if the worktree turns out to be on another branch.
  public func changes(for session: SessionSummary) async throws -> WorktreeChanges {
    let reader = try await reader(for: session)
    let root = reader.git.root
    async let early = pullRequests?.detail(root: root, branch: session.branch)
    var changes: WorktreeChanges
    do {
      changes = try await reader.changes(sessionId: session.id, now: now())
    } catch {
      _ = await early
      throw WorktreeWriter.describe(error, fallback: "git status failed in this worktree.")
    }
    let detail = await early
    if let branch = changes.branch, !changes.isDefaultBranch {
      changes.pullRequest = branch == session.branch ? detail : await pullRequests?.detail(root: root, branch: branch)
    }
    return changes
  }

  /// One file's diff; `path` must be listed by the worktree's status right now.
  public func diff(for session: SessionSummary, path: String) async throws -> FileDiff {
    guard ChangesPath.isSafe(path) else { throw WorktreeWriter.refused("Not a file in this worktree.") }
    let reader = try await reader(for: session)
    do {
      let status = try await reader.status()
      guard let file = status.files.first(where: { $0.path == path }) else {
        throw WireError(code: .unknownSession, message: "This file has no changes any more.")
      }
      let parsed = try await reader.diff(of: file, unborn: status.unborn)
      return FileDiff(
        sessionId: session.id, path: path, lines: parsed.lines, truncated: parsed.truncated, binary: parsed.binary
      )
    } catch {
      throw WorktreeWriter.describe(error, fallback: "git diff failed in this worktree.")
    }
  }

  /// The "Whole PR" view (TAM-54): the branch against the merge base with its pull request's base (else the
  /// default branch), committed changes only. The PR is looked up for the branch the worktree is on now.
  public func branchDiff(for session: SessionSummary) async throws -> BranchDiff {
    let reader = try await reader(for: session)
    do {
      let status = try await reader.status()
      let pullRequest = await pullRequests?.detail(root: reader.git.root, branch: status.head)
      return try await reader.branchDiff(
        sessionId: session.id, status: status, pullRequestBase: pullRequest?.baseBranch, now: now()
      )
    } catch {
      throw WorktreeWriter.describe(error, fallback: "git diff failed in this worktree.")
    }
  }

  /// `versions` holds the version of each path the user saw (`ClientFrame.commitFiles`); empty for `commit`.
  public func commit(
    for session: SessionSummary, message: String, paths: [String], versions: [String: String] = [:],
    confirmDefaultBranch: Bool
  ) async throws {
    let writer = try await WorktreeWriter(reader: reader(for: session))
    let files = paths.map { WorktreeWriter.Ticked(path: $0, version: versions[$0]) }
    try await writer.commit(message: message, files: files, confirmDefaultBranch: confirmDefaultBranch)
  }

  public func push(for session: SessionSummary, confirmDefaultBranch: Bool) async throws {
    let writer = try await WorktreeWriter(reader: reader(for: session))
    try await writer.push(confirmDefaultBranch: confirmDefaultBranch)
    await pullRequests?.forget(root: writer.git.root)
  }
}

/// Pull request details per worktree branch from the GitHub CLI, cached for `ttl` (30 s) so the Changes tab's
/// refreshes do not call GitHub every few seconds. Default branches are skipped; without `gh`, nil.
public actor PullRequestDetailCache {
  private let runner: any CommandRunner
  private let lookups: GitHubLookups
  private let ghPath: String
  private let ttl: TimeInterval
  private let now: @Sendable () -> Date
  private var cache: [String: (detail: PullRequestDetail?, fetchedAt: Date)] = [:]

  public init(
    runner: any CommandRunner,
    lookups: GitHubLookups,
    ghPath: String,
    ttl: TimeInterval = 30,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.runner = runner
    self.lookups = lookups
    self.ghPath = ghPath
    self.ttl = ttl
    self.now = now
  }

  /// Nil without asking GitHub while lookups are off.
  public func detail(root: String, branch: String?) async -> PullRequestDetail? {
    guard lookups.isAllowed, let branch, !branch.isEmpty, !branch.hasPrefix("-"),
          !WorktreeReader.protectedBranches.contains(branch)
    else { return nil }
    let key = root + "\u{0}" + branch
    if let entry = cache[key], now().timeIntervalSince(entry.fetchedAt) < ttl {
      return entry.detail
    }
    let request = CommandRequest(
      ghPath, ["pr", "view", branch, "--json", PullRequestDetailParser.fields],
      timeout: .seconds(8),
      maxOutputBytes: 256 * 1024,
      environment: ["GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "NO_COLOR": "1"],
      currentDirectory: root
    )
    var detail: PullRequestDetail?
    if let result = try? await runner.run(request), result.status == 0, !result.truncated {
      detail = PullRequestDetailParser.detail(result.stdout)
    }
    if cache.count >= 128 {
      cache.removeAll()
    }
    cache[key] = (detail, now())
    return detail
  }

  /// After a push the PR's checks start over: fetch again next time.
  public func forget(root: String) {
    cache = cache.filter { !$0.key.hasPrefix(root + "\u{0}") }
  }
}
