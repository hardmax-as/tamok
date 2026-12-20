import Foundation
import Observation

/// Off-main-actor local Git stats reader.
nonisolated protocol RepoStatsGitReading: Sendable {
  func headSHA(worktree: String) async -> String?
  func commitCount(worktree: String) async -> Int?
  func recentCommits(worktree: String, limit: Int) async -> [RepoCommitItem]?
}

/// Off-main-actor GitHub CLI issue reader (invoked ONLY when GitHub lookups are enabled).
nonisolated protocol RepoStatsIssueReading: Sendable {
  func openIssueCount(repository: String) async -> RepoIssueCount?
  func openIssues(repository: String, limit: Int) async -> [RepoIssueItem]?
}

/// Read-only, environment-sanitized local Git reader with strict <= 3s timeouts and disabled hooks/protocols.
nonisolated struct LocalRepoStatsGitReader: RepoStatsGitReading {
  static let timeout: Duration = .seconds(3)

  static func sanitizedEnvironment(
    host: [String: String] = ProcessInfo.processInfo.environment
  ) -> [String: String] {
    var env = WorktreeDiffGit.sanitizedEnvironment(host: host)
    env["GIT_ALLOW_PROTOCOL"] = ""
    env["GIT_NO_LAZY_FETCH"] = "1"
    env["GIT_TERMINAL_PROMPT"] = "0"
    env["GIT_OPTIONAL_LOCKS"] = "0"
    return env
  }

  static func gitArguments(worktree: String, subcommand: [String]) -> [String] {
    [
      "--no-optional-locks",
      "-c", "core.hooksPath=/dev/null",
      "-c", "core.fsmonitor=false",
      "-c", "core.quotepath=false",
      "-c", "color.ui=false",
      "-c", "submodule.recurse=false",
      "-C", worktree,
    ] + subcommand
  }

  @concurrent func headSHA(worktree: String) async -> String? {
    guard LocalRepositories.directoryExists(worktree) else { return nil }
    let data = LocalCommand.read(
      "/usr/bin/git",
      Self.gitArguments(worktree: worktree, subcommand: ["rev-parse", "--verify", "HEAD"]),
      environment: Self.sanitizedEnvironment(),
      timeout: Self.timeout,
      maxBytes: 4096
    )
    return data.flatMap(RepoStatsParsers.parseHeadSHA)
  }

  @concurrent func commitCount(worktree: String) async -> Int? {
    guard LocalRepositories.directoryExists(worktree) else { return nil }
    let data = LocalCommand.read(
      "/usr/bin/git",
      Self.gitArguments(worktree: worktree, subcommand: ["rev-list", "--count", "HEAD"]),
      environment: Self.sanitizedEnvironment(),
      timeout: Self.timeout,
      maxBytes: 4096
    )
    return data.flatMap(RepoStatsParsers.parseCommitCount)
  }

  @concurrent func recentCommits(worktree: String, limit: Int = 10) async -> [RepoCommitItem]? {
    guard LocalRepositories.directoryExists(worktree) else { return nil }
    let bounded = max(1, min(limit, 25))
    let data = LocalCommand.read(
      "/usr/bin/git",
      Self.gitArguments(
        worktree: worktree,
        subcommand: ["log", "-n", "\(bounded)", "--format=\(RepoStatsParsers.commitLogFormat)"]
      ),
      environment: Self.sanitizedEnvironment(),
      timeout: Self.timeout,
      maxBytes: 128 * 1024
    )
    return data.map { RepoStatsParsers.parseCommits($0, limit: bounded) }
  }
}

/// Read-only GitHub CLI issue reader (`gh issue list`). Invoked ONLY when the user opts in to GitHub lookups.
nonisolated struct GhRepoStatsIssueReader: RepoStatsIssueReading {
  let ghPath: String
  static let timeout: Duration = .seconds(4)

  static func installed(
    isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
  ) -> GhRepoStatsIssueReader? {
    ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"].first(where: isExecutable).map(Self.init)
  }

  @concurrent func openIssueCount(repository: String) async -> RepoIssueCount? {
    guard LocalRepositories.directoryExists(repository) else { return nil }
    let data = LocalCommand.read(
      ghPath,
      ["issue", "list", "--state", "open", "--limit", "\(RepoStatsParsers.issueCountLimit)", "--json", "number"],
      environment: ghEnvironment(),
      currentDirectory: repository,
      timeout: Self.timeout,
      maxBytes: 256 * 1024
    )
    return data.flatMap { RepoStatsParsers.parseIssueCount($0, limit: RepoStatsParsers.issueCountLimit) }
  }

  @concurrent func openIssues(repository: String, limit: Int = RepoStatsParsers.maxIssues) async -> [RepoIssueItem]? {
    guard LocalRepositories.directoryExists(repository) else { return nil }
    let bounded = max(1, min(limit, 30))
    let data = LocalCommand.read(
      ghPath,
      ["issue", "list", "--state", "open", "--limit", "\(bounded)", "--json", RepoStatsParsers.issueFields],
      environment: ghEnvironment(),
      currentDirectory: repository,
      timeout: Self.timeout,
      maxBytes: 1024 * 1024
    )
    return data.flatMap { RepoStatsParsers.parseIssues($0, limit: bounded) }
  }

  private func ghEnvironment() -> [String: String] {
    var env = ProcessInfo.processInfo.environment
    env.merge(
      ["GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "GH_SPINNER_DISABLED": "1", "NO_COLOR": "1"]
    ) { $1 }
    return env
  }
}

/// Caches local Git commit stats by `(worktreePath, HEAD)` and opt-in GitHub issue data by repository.
@Observable
final class RepoStatsStore {
  static let shared = RepoStatsStore()
  static let issueCountCacheInterval: TimeInterval = 120
  static let issueListCacheInterval: TimeInterval = 60
  static let maxCacheEntries = 64

  nonisolated struct CommitCacheKey: Hashable, Sendable {
    let worktreePath: String
    let headSHA: String
  }

  enum IssuesLoadState: Equatable {
    case idle
    case loading
    case loaded([RepoIssueItem])
    case failed
  }

  enum CommitsLoadState: Equatable {
    case idle
    case loading
    case loaded([RepoCommitItem])
    case failed
  }

  private(set) var commitCountByWorktree: [String: Int] = [:]
  private(set) var commitsStateByWorktree: [String: CommitsLoadState] = [:]
  private(set) var issueCountByRepository: [String: RepoIssueCount] = [:]
  private(set) var issuesStateByRepository: [String: IssuesLoadState] = [:]

  @ObservationIgnored private var cachedCommitCounts: [CommitCacheKey: Int] = [:]
  @ObservationIgnored private var cachedCommitLogs: [CommitCacheKey: [RepoCommitItem]] = [:]
  @ObservationIgnored private var latestHeadByWorktree: [String: String] = [:]
  @ObservationIgnored private var issueCountFetchedAt: [String: Date] = [:]
  @ObservationIgnored private var issueListFetchedAt: [String: Date] = [:]
  @ObservationIgnored private var githubGeneration = 0
  @ObservationIgnored private let gitReader: any RepoStatsGitReading
  @ObservationIgnored private let issueReader: (any RepoStatsIssueReading)?
  @ObservationIgnored private let now: () -> Date

  init(
    gitReader: any RepoStatsGitReading = LocalRepoStatsGitReader(),
    issueReader: (any RepoStatsIssueReading)? = GhRepoStatsIssueReader.installed(),
    now: @escaping () -> Date = Date.init
  ) {
    self.gitReader = gitReader
    self.issueReader = issueReader
    self.now = now
  }

  var canLookUpIssues: Bool {
    issueReader != nil
  }

  func commitCount(for worktreePath: String) -> Int? {
    commitCountByWorktree[worktreePath]
  }

  func commitsState(for worktreePath: String) -> CommitsLoadState {
    commitsStateByWorktree[worktreePath] ?? .idle
  }

  func issueCount(for repository: String) -> RepoIssueCount? {
    issueCountByRepository[repository]
  }

  func issuesState(for repository: String) -> IssuesLoadState {
    issuesStateByRepository[repository] ?? .idle
  }

  /// Refreshes local commit count, hitting the `(worktreePath, HEAD)` cache whenever HEAD is unchanged.
  func refreshCommitCount(worktreePath: String) async {
    guard let head = await gitReader.headSHA(worktree: worktreePath) else {
      commitCountByWorktree.removeValue(forKey: worktreePath)
      latestHeadByWorktree.removeValue(forKey: worktreePath)
      return
    }
    latestHeadByWorktree[worktreePath] = head
    let key = CommitCacheKey(worktreePath: worktreePath, headSHA: head)
    if let cached = cachedCommitCounts[key] {
      commitCountByWorktree[worktreePath] = cached
      return
    }
    guard let count = await gitReader.commitCount(worktree: worktreePath) else { return }
    pruneCacheIfNeeded(&cachedCommitCounts)
    cachedCommitCounts[key] = count
    if latestHeadByWorktree[worktreePath] == head {
      commitCountByWorktree[worktreePath] = count
    }
  }

  /// Loads the last 10 commits on demand when the Commits section opens, cached by `(worktreePath, HEAD)`.
  func loadRecentCommits(worktreePath: String, force: Bool = false) async {
    guard let head = await gitReader.headSHA(worktree: worktreePath) else {
      commitsStateByWorktree[worktreePath] = .failed
      return
    }
    latestHeadByWorktree[worktreePath] = head
    let key = CommitCacheKey(worktreePath: worktreePath, headSHA: head)
    if !force, let cached = cachedCommitLogs[key] {
      commitsStateByWorktree[worktreePath] = .loaded(cached)
      return
    }
    commitsStateByWorktree[worktreePath] = .loading
    guard let commits = await gitReader.recentCommits(worktree: worktreePath, limit: 10) else {
      commitsStateByWorktree[worktreePath] = .failed
      return
    }
    pruneCacheIfNeeded(&cachedCommitLogs)
    cachedCommitLogs[key] = commits
    if latestHeadByWorktree[worktreePath] == head {
      commitsStateByWorktree[worktreePath] = .loaded(commits)
    }
  }

  /// Refreshes open issue count for the pill ONLY when GitHub lookups are enabled for this repository.
  func refreshOpenIssueCount(repository: String, githubAllowed: Bool, force: Bool = false) async {
    guard githubAllowed else {
      clearGitHubData(for: repository)
      return
    }
    guard let issueReader else { return }
    let time = now()
    if !force, let fetched = issueCountFetchedAt[repository],
       time.timeIntervalSince(fetched) < Self.issueCountCacheInterval
    {
      return
    }
    let started = githubGeneration
    issueCountFetchedAt[repository] = time
    guard let count = await issueReader.openIssueCount(repository: repository), githubGeneration == started else {
      return
    }
    issueCountByRepository[repository] = count
  }

  /// Loads up to 15 open issues strictly on demand when the user opens Issues and GitHub lookups are enabled.
  func loadOpenIssues(repository: String, githubAllowed: Bool, force: Bool = false) async {
    guard githubAllowed else {
      clearGitHubData(for: repository)
      return
    }
    guard let issueReader else {
      issuesStateByRepository[repository] = .failed
      return
    }
    let time = now()
    if !force, case .loaded = issuesStateByRepository[repository],
       let fetched = issueListFetchedAt[repository],
       time.timeIntervalSince(fetched) < Self.issueListCacheInterval
    {
      return
    }
    let started = githubGeneration
    issuesStateByRepository[repository] = .loading
    guard let issues = await issueReader.openIssues(repository: repository, limit: RepoStatsParsers.maxIssues),
          githubGeneration == started
    else {
      if githubGeneration == started {
        issuesStateByRepository[repository] = .failed
      }
      return
    }
    issueListFetchedAt[repository] = now()
    issuesStateByRepository[repository] = .loaded(issues)
    if issues.count < RepoStatsParsers.maxIssues {
      issueCountByRepository[repository] = .exact(issues.count)
    } else if issueCountByRepository[repository] == nil {
      issueCountByRepository[repository] = .atLeast(issues.count)
    }
  }

  func clearGitHubData() {
    githubGeneration += 1
    issueCountByRepository = [:]
    issuesStateByRepository = [:]
    issueCountFetchedAt = [:]
    issueListFetchedAt = [:]
  }

  func clearGitHubData(for repository: String) {
    githubGeneration += 1
    issueCountByRepository.removeValue(forKey: repository)
    issuesStateByRepository.removeValue(forKey: repository)
    issueCountFetchedAt.removeValue(forKey: repository)
    issueListFetchedAt.removeValue(forKey: repository)
  }

  private func pruneCacheIfNeeded(_ cache: inout [CommitCacheKey: some Any]) {
    if cache.count >= Self.maxCacheEntries {
      cache.removeAll(keepingCapacity: true)
    }
  }
}
