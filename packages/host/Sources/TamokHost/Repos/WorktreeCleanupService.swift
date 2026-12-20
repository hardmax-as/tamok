import Foundation
import TamokProtocol

/// On-demand, bounded Git worktree storage inspection and safe `git worktree remove` for paired clients.
/// Never polls in the background; every scan and removal runs only in response to an explicit client request.
public struct WorktreeCleanupService: Sendable {
  public static let defaultMaxConcurrency = 4
  public static let defaultMaxEntries = 200_000

  let runner: any CommandRunner
  let git: String
  let perWorktreeTimeout: Duration
  let removeTimeout: Duration
  let maxConcurrency: Int
  let maxEntries: Int
  let requireExistingPaths: Bool
  let now: @Sendable () -> Date

  static let gitEnvironment: [String: String] = GitEnvironment.make(
    GitCommand.controls.merging(["GIT_ALLOW_PROTOCOL": "", "GIT_NO_LAZY_FETCH": "1"]) { _, new in new }
  )

  public init(
    runner: any CommandRunner = ProcessCommandRunner(),
    git: String = "/usr/bin/git",
    perWorktreeTimeout: Duration = .seconds(6),
    removeTimeout: Duration = .seconds(20),
    maxConcurrency: Int = defaultMaxConcurrency,
    maxEntries: Int = defaultMaxEntries,
    requireExistingPaths: Bool = true,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.runner = runner
    self.git = git
    self.perWorktreeTimeout = perWorktreeTimeout
    self.removeTimeout = removeTimeout
    self.maxConcurrency = max(1, maxConcurrency)
    self.maxEntries = maxEntries
    self.requireExistingPaths = requireExistingPaths
    self.now = now
  }

  static func gitArguments(in directory: String) -> [String] {
    [
      "--no-optional-locks", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false",
      "-c", "submodule.recurse=false", "-C", directory,
    ]
  }

  struct Candidate: Sendable {
    let repositoryRoot: String
    let repositoryName: String
    let path: String
    let branch: String?
    let isMainCheckout: Bool
    let pullRequest: PullRequestBadge?
    let activeAgentNames: [String]
    let hasLiveTerminal: Bool
  }

  /// Scans all cataloged Git worktrees with bounded concurrency, disk traversal caps, and live session cross-checks.
  public func scan(repos: [RepoEntry], sessions: [SessionSummary]) async -> WorktreeCleanupReport {
    let (candidates, truncated) = buildCandidates(repos: repos, sessions: sessions)
    guard !candidates.isEmpty else {
      return WorktreeCleanupReport(items: [], scannedAt: now(), truncated: truncated)
    }
    let measured = await measureAll(candidates)
    let sorted = measured.sorted(by: Self.sortOrder)
    return WorktreeCleanupReport(items: sorted, scannedAt: now(), truncated: truncated).sanitized()
  }

  /// Safely removes one cataloged non-main Git worktree after re-verifying catalog membership, live sessions,
  /// and uncommitted changes.
  public func remove(
    repositoryRoot: String,
    path: String,
    confirmDirty: Bool,
    repos: [RepoEntry],
    sessions: [SessionSummary]
  ) async throws {
    let match = try validateCatalogedTarget(
      repositoryRoot: repositoryRoot, path: path, repos: repos, sessions: sessions
    )
    try await checkDirtyBeforeRemove(at: match.worktree.path, confirmDirty: confirmDirty)
    try await runGitRemove(repoRoot: match.repo.id, targetPath: match.worktree.path, force: confirmDirty)
  }
}

private extension WorktreeCleanupService {
  func validateCatalogedTarget(
    repositoryRoot: String,
    path: String,
    repos: [RepoEntry],
    sessions: [SessionSummary]
  ) throws -> (repo: RepoEntry, worktree: WorktreeEntry) {
    guard let match = resolveCatalogedWorktree(repositoryRoot: repositoryRoot, path: path, repos: repos) else {
      throw WireError(code: .notSupported, message: "This worktree is not listed in this Mac's repository catalog.")
    }
    let canonicalRoot = Self.canonicalPath(match.repo.id)
    let canonicalTarget = Self.canonicalPath(match.worktree.path)
    guard !match.worktree.isMain, canonicalTarget != canonicalRoot else {
      throw WireError(code: .refused, message: "The default checkout cannot be deleted.")
    }
    let activity = Self.sessionActivity(for: match.worktree.path, sessions: sessions)
    if !activity.activeAgentNames.isEmpty {
      throw WireError(code: .refused, message: "Stop the running agent in this worktree before deleting it.")
    }
    if activity.hasLiveTerminal {
      throw WireError(code: .refused, message: "Close open terminals in this worktree before deleting it.")
    }
    return match
  }

  func checkDirtyBeforeRemove(at path: String, confirmDirty: Bool) async throws {
    guard !confirmDirty else { return }
    guard let dirty = await dirtyFileCount(at: path) else {
      throw WireError(
        code: .refused,
        message: "Git status could not be verified for this worktree. Confirm before deleting."
      )
    }
    if dirty > 0 {
      let noun = dirty == 1 ? "file" : "files"
      throw WireError(
        code: .refused,
        message: "This worktree has \(dirty) uncommitted or untracked \(noun). Confirm before deleting."
      )
    }
  }

  func runGitRemove(repoRoot: String, targetPath: String, force: Bool) async throws {
    var args = Self.gitArguments(in: repoRoot) + ["worktree", "remove"]
    if force {
      args.append("--force")
    }
    args += ["--", targetPath]
    let request = CommandRequest(
      git,
      args,
      timeout: removeTimeout,
      maxOutputBytes: 16 * 1024,
      environment: Self.gitEnvironment,
      inheritsEnvironment: false
    )
    let result: CommandResult
    do {
      result = try await runner.run(request)
    } catch {
      throw WireError(code: .adapterFailed, message: "Timed out or failed while running git worktree remove.")
    }
    guard result.status == 0 else {
      let lower = (String(bytes: result.stderr, encoding: .utf8) ?? "").lowercased()
      if lower.contains("modified or untracked") || lower.contains("use --force") {
        throw WireError(
          code: .refused,
          message: "This worktree has uncommitted or untracked files. Confirm before deleting."
        )
      }
      throw WireError(code: .adapterFailed, message: "Git could not remove this worktree.")
    }
  }

  func buildCandidates(repos: [RepoEntry], sessions: [SessionSummary]) -> ([Candidate], Bool) {
    var candidates: [Candidate] = []
    var seenPaths: Set<String> = []

    for repo in repos where repo.kind == .git {
      let worktrees = repo.worktrees ?? [WorktreeEntry(path: repo.id, branch: nil, isMain: true)]
      for worktree in worktrees {
        let canonical = Self.canonicalPath(worktree.path)
        guard seenPaths.insert(canonical).inserted else { continue }
        if requireExistingPaths, !Self.directoryExists(at: worktree.path) {
          continue
        }
        if candidates.count >= WorktreeCleanupReport.maxItems {
          return (candidates, true)
        }
        let activity = Self.sessionActivity(for: worktree.path, sessions: sessions)
        let isMain = worktree.isMain || canonical == Self.canonicalPath(repo.id)
        candidates.append(Candidate(
          repositoryRoot: repo.id,
          repositoryName: repo.name,
          path: worktree.path,
          branch: worktree.branch,
          isMainCheckout: isMain,
          pullRequest: activity.pullRequest,
          activeAgentNames: activity.activeAgentNames,
          hasLiveTerminal: activity.hasLiveTerminal
        ))
      }
    }
    return (candidates, false)
  }

  func resolveCatalogedWorktree(
    repositoryRoot: String,
    path: String,
    repos: [RepoEntry]
  ) -> (repo: RepoEntry, worktree: WorktreeEntry)? {
    let wantRoot = Self.canonicalPath(repositoryRoot)
    let wantPath = Self.canonicalPath(path)
    for repo in repos where repo.kind == .git && Self.canonicalPath(repo.id) == wantRoot {
      let worktrees = repo.worktrees ?? [WorktreeEntry(path: repo.id, branch: nil, isMain: true)]
      if let found = worktrees.first(where: { Self.canonicalPath($0.path) == wantPath }) {
        return (repo, found)
      }
    }
    return nil
  }

  static func directoryExists(at path: String) -> Bool {
    var isDir: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
  }
}
