import Foundation
import Observation
import TamokClient
import TamokProtocol

// PR state and checks on every checkout row (TAM-157). The Workspace lists the checkouts itself
// (`LocalRepositories`), so it also asks `gh` about them: one `gh pr list` per repository, never one per row,
// and only while the host on this Mac has `githubLookups` on. The Workspace reads that switch from the host and
// writes it only through the host's settings API, after the user answers; it never edits config.json.

/// One `gh pr list --json` answer → the badge for each head branch. gh's output is untrusted: capped by the
/// caller, decoded with only the fields read, never logged.
nonisolated enum PullRequestList {
  static let fields = "number,title,state,isDraft,headRefName,isCrossRepository,statusCheckRollup,url"
  /// Newest first. A checkout whose PR is older than the newest 200 shows no PR.
  static let limit = 200
  static let maxChecks = 500

  private struct Item: Decodable {
    var number: Int?
    var title: String?
    var state: String?
    var isDraft: Bool?
    var headRefName: String?
    var isCrossRepository: Bool?
    var url: String?
    var statusCheckRollup: [Check]?
  }

  /// A check run (`conclusion`, `status`) or a commit status such as `local-ci` (`state`).
  private struct Check: Decodable {
    var conclusion: String?
    var state: String?
    var status: String?
  }

  /// Nil when the output is not a PR list. PRs from forks are skipped: their head branch lives in another
  /// repository, so a local branch with the same name is not theirs.
  static func parse(_ data: Data) -> [String: PullRequestBadge]? {
    guard let items = try? JSONDecoder().decode([Item].self, from: data) else { return nil }
    var result: [String: PullRequestBadge] = [:]
    for item in items.prefix(limit) {
      guard let number = item.number, number > 0, let state = item.state, item.isCrossRepository != true,
            let branch = item.headRefName, !branch.isEmpty, branch.count <= 255 else { continue }
      let checks = PullRequestBadge.Checks.rollup((item.statusCheckRollup ?? []).prefix(maxChecks).lazy.map {
        PullRequestBadge.Checks.result(conclusion: $0.conclusion, state: $0.state, status: $0.status)
      })
      let badge = PullRequestBadge(
        number: number, state: badgeState(state, draft: item.isDraft == true), checks: checks,
        url: safeURL(item.url), title: item.title.map { VTSanitizer.plainText(String($0.prefix(240))) }
      )
      if let existing = result[branch], !prefer(badge, over: existing) {
        continue
      }
      result[branch] = badge
    }
    return result
  }

  static func badgeState(_ name: String, draft: Bool) -> PullRequestBadge.State {
    switch name.uppercased() {
    case "OPEN": draft ? .draft : .open
    case "MERGED": .merged
    case "CLOSED": .closed
    default: .unknown
    }
  }

  /// A branch reused after its PR merged shows the open PR; otherwise the newest.
  static func prefer(_ candidate: PullRequestBadge, over existing: PullRequestBadge) -> Bool {
    func live(_ badge: PullRequestBadge) -> Bool {
      badge.state == .open || badge.state == .draft
    }
    if live(candidate) != live(existing) {
      return live(candidate)
    }
    return candidate.number > existing.number
  }

  /// Only plain https links, opened by a click and never fetched.
  static func safeURL(_ text: String?) -> String? {
    guard let text, text.count <= 512, !text.contains(where: \.isWhitespace), let url = URL(string: text),
          url.scheme == "https", url.host() != nil, url.user() == nil, url.password() == nil else { return nil }
    return text
  }
}

/// Where the badges for one repository come from. Nil means the lookup failed (no `gh`, signed out, no
/// GitHub remote, rate limited, timed out); an empty answer means no PRs.
nonisolated protocol PullRequestLookup: Sendable {
  func pullRequests(repository: String) async -> [String: PullRequestBadge]?
}

/// The GitHub CLI, read-only: `gh pr list` in the repository's main checkout.
nonisolated struct GhPullRequestLookup: PullRequestLookup {
  let ghPath: String

  /// gh in the usual install places; an app opened from Finder has neither Homebrew directory on its PATH.
  static func installed(
    isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
  ) -> GhPullRequestLookup? {
    ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"].first(where: isExecutable).map(Self.init)
  }

  @concurrent func pullRequests(repository: String) async -> [String: PullRequestBadge]? {
    guard LocalRepositories.directoryExists(repository) else { return nil }
    var environment = ProcessInfo.processInfo.environment
    environment.merge(
      ["GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "GH_SPINNER_DISABLED": "1", "NO_COLOR": "1"]
    ) { $1 }
    return LocalCommand.read(
      ghPath,
      ["pr", "list", "--state", "all", "--limit", String(PullRequestList.limit), "--json", PullRequestList.fields],
      environment: environment, currentDirectory: repository, timeout: .seconds(20), maxBytes: 4 * 1024 * 1024
    ).flatMap(PullRequestList.parse)
  }
}

/// The badges by repository and head branch. Each repository is asked at most every `interval`, or after
/// `activationInterval` when the window becomes active; a failure waits twice as long each time, up to
/// `maxBackoff`, and keeps the last badges. Lookups run off the main actor, two at a time, so the sidebar
/// never waits for them.
@Observable
final class WorktreePullRequests {
  static let interval: TimeInterval = 120
  static let activationInterval: TimeInterval = 20
  static let maxBackoff: TimeInterval = 900
  static let maxConcurrent = 2
  /// Default branches never get a badge, as on the phone.
  static let defaultBranches: Set<String> = ["main", "master", "develop", "dev"]

  private(set) var badges: [String: [String: PullRequestBadge]] = [:]

  private struct Attempt {
    var succeededAt: Date?
    var failures = 0
    var retryAt: Date
  }

  @ObservationIgnored private var attempts: [String: Attempt] = [:]
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private(set) var refreshing = false
  @ObservationIgnored private let lookup: (any PullRequestLookup)?
  @ObservationIgnored private let now: () -> Date

  init(lookup: (any PullRequestLookup)?, now: @escaping () -> Date = Date.init) {
    self.lookup = lookup
    self.now = now
  }

  var canLookUp: Bool {
    lookup != nil
  }

  func badge(repository: String, branch: String?) -> PullRequestBadge? {
    guard let branch, !Self.defaultBranches.contains(branch) else { return nil }
    return badges[repository]?[branch]
  }

  /// Lookups turned off: every badge goes at once, and answers still on their way are dropped.
  func clear() {
    generation += 1
    attempts = [:]
    if !badges.isEmpty {
      badges = [:]
    }
  }

  /// Looks up each due repository once. A refresh already running answers for this one.
  func refresh(repositories: [String], activation: Bool = false) async {
    guard let lookup, !refreshing else { return }
    let listed = Set(repositories)
    attempts = attempts.filter { listed.contains($0.key) }
    if badges.keys.contains(where: { !listed.contains($0) }) {
      badges = badges.filter { listed.contains($0.key) }
    }
    let time = now()
    let due = repositories.filter { isDue($0, at: time, activation: activation) }
    guard !due.isEmpty else { return }
    refreshing = true
    defer { refreshing = false }
    let started = generation
    await withTaskGroup(of: (String, [String: PullRequestBadge]?).self) { group in
      var pending = due.makeIterator()
      for _ in 0 ..< Self.maxConcurrent {
        if let repository = pending.next() {
          group.addTask { await (repository, lookup.pullRequests(repository: repository)) }
        }
      }
      while let (repository, answer) = await group.next() {
        if generation == started {
          record(answer, for: repository)
        }
        if let repository = pending.next() {
          group.addTask { await (repository, lookup.pullRequests(repository: repository)) }
        }
      }
    }
  }

  private func isDue(_ repository: String, at time: Date, activation: Bool) -> Bool {
    guard let attempt = attempts[repository] else { return true }
    if attempt.failures > 0 {
      return time >= attempt.retryAt
    }
    guard let succeeded = attempt.succeededAt else { return true }
    return time.timeIntervalSince(succeeded) >= (activation ? Self.activationInterval : Self.interval)
  }

  private func record(_ answer: [String: PullRequestBadge]?, for repository: String) {
    let time = now()
    guard let answer else {
      var attempt = attempts[repository] ?? Attempt(retryAt: time)
      attempt.failures += 1
      let wait = min(Self.interval * pow(2, Double(attempt.failures)), Self.maxBackoff)
      attempt.retryAt = time.addingTimeInterval(wait)
      attempts[repository] = attempt
      return
    }
    attempts[repository] = Attempt(succeededAt: time, retryAt: time.addingTimeInterval(Self.interval))
    if badges[repository] != answer {
      badges[repository] = answer
    }
  }
}

/// Read-only status of the local GitHub CLI (`gh`) installation and login state.
nonisolated enum GhCLIAuthState: Equatable, Sendable {
  case available
  case notInstalled
  case notAuthenticated
}

/// Bounded, read-only check of whether `gh` is installed and signed in (`gh auth status`).
nonisolated enum GhAuthChecker {
  static func ghPath(
    isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
  ) -> String? {
    ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"].first(where: isExecutable)
  }

  @concurrent static func check(
    ghPath: String? = ghPath(),
    run: @escaping @Sendable (String, [String], [String: String], Duration) -> Data? = { exe, args, env, timeout in
      LocalCommand.read(exe, args, environment: env, timeout: timeout, maxBytes: 16 * 1024)
    }
  ) async -> GhCLIAuthState {
    guard let ghPath else { return .notInstalled }
    var env = ProcessInfo.processInfo.environment
    env.merge(
      ["GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "GH_SPINNER_DISABLED": "1", "NO_COLOR": "1"]
    ) { $1 }
    return run(ghPath, ["auth", "status"], env, .seconds(3)) != nil ? .available : .notAuthenticated
  }
}

/// Whether Tamok may ask GitHub, via either the local Workspace opt-in or the host on this Mac.
enum PullRequestOptIn: Equatable {
  case on
  case off
  /// Never answered, and the host has `gh`: the Workspace asks once.
  case undecided
}

/// The host's saved choice, read-only, for when no host on this Mac is paired with the Workspace. Nil when the
/// file or the key is missing or unreadable.
nonisolated enum LocalHostConfig {
  private struct File: Decodable { var githubLookups: Bool? }

  @concurrent static func githubLookups(directory: URL) async -> Bool? {
    guard let handle = try? FileHandle(forReadingFrom: directory.appending(path: "config.json")) else { return nil }
    defer { try? handle.close() }
    guard let bytes = try? handle.read(upToCount: 65537), bytes.count <= 65536 else { return nil }
    return (try? JSONDecoder().decode(File.self, from: bytes))?.githubLookups
  }
}

extension Workspace {
  static let localGitHubLookupsKey = "workspace.githubLookups.enabled"

  /// Live paired hosts on this Mac's loopback address: the only hosts whose settings speak for this Mac.
  var localHosts: [WorkspaceHost] {
    hosts.filter { $0.endpoint.map(Self.isLoopback) == true && $0.enabled && $0.store.connection.isLive }
  }

  var pullRequestOptIn: PullRequestOptIn {
    if let pending = pendingGitHubLookups {
      return pending ? .on : .off
    }
    let settings = localHosts.compactMap(\.store.hostSettings)
    if !settings.isEmpty {
      if settings.contains(where: { $0.githubLookups == true }) {
        return .on
      }
      if settings.contains(where: { $0.githubLookupsUndecided == true }) {
        return .undecided
      }
      return .off
    }
    if let localGitHubLookups {
      return localGitHubLookups ? .on : .off
    }
    return savedGitHubLookups == true ? .on : .off
  }

  /// Saves the explicit local Workspace GitHub lookups preference, syncs to any connected loopback hosts,
  /// and refreshes or clears cached pull request and issue state immediately.
  func setLocalGitHubLookups(_ allow: Bool) async {
    pendingGitHubLookups = allow
    defer { pendingGitHubLookups = nil }
    localGitHubLookups = allow
    defaults?.set(allow, forKey: Self.localGitHubLookupsKey)
    askedAboutPullRequests = true
    for host in localHosts {
      try? await host.connection?.updateSettings([
        SettingChange(key: HostSettingKey.githubLookups, value: .bool(allow)),
      ])
    }
    if allow {
      await refreshPullRequests(activation: true)
    } else {
      pullRequests.clear()
      inspector.pullRequestDetails.clear()
      RepoStatsStore.shared.clearGitHubData()
    }
  }

  /// The host to ask "Show pull request status?", once per launch: a host on this Mac that was never answered.
  var pullRequestQuestionHost: WorkspaceHost? {
    guard !askedAboutPullRequests, pullRequests.canLookUp else { return nil }
    return localHosts.first { $0.store.hostSettings?.githubLookupsUndecided == true }
  }

  /// The user's answer, saved by the host (audited there). A failed save asks again on the next launch.
  func answerPullRequestQuestion(_ host: WorkspaceHost, allow: Bool) async {
    askedAboutPullRequests = true
    do {
      try await host.connection?.updateSettings([
        SettingChange(key: HostSettingKey.githubLookups, value: .bool(allow)),
      ])
      localGitHubLookups = allow
      defaults?.set(allow, forKey: Self.localGitHubLookupsKey)
    } catch {}
    await refreshPullRequests(activation: true)
  }

  /// Rereads the switch, then asks gh about each repository that is due. Called by the sidebar's timer and when
  /// the window becomes active.
  func refreshPullRequests(activation: Bool = false) async {
    await readPullRequestSwitch(force: activation)
    let repositories = local?.repos.filter { $0.kind == .git }.map(\.id) ?? []
    await refreshPullRequests(repositories: repositories, activation: activation)
  }

  func refreshPullRequests(repositories: [String], activation: Bool = false) async {
    guard pullRequestOptIn == .on else {
      pullRequests.clear()
      inspector.pullRequestDetails.clear()
      return
    }
    let allowed = repositories.filter { local?.repositorySettings.allowsGitHubLookups(for: $0) ?? true }
    await pullRequests.refresh(repositories: allowed, activation: activation)
  }

  /// The phone can change the switch at any time, so settings are read again at most once a minute.
  private func readPullRequestSwitch(force: Bool) async {
    let time = Date()
    guard force || time.timeIntervalSince(pullRequestSwitchReadAt) >= 60 else { return }
    pullRequestSwitchReadAt = time
    for host in localHosts {
      try? await host.connection?.readSettings()
    }
    if let directory = local?.hostConfigDirectory {
      savedGitHubLookups = await LocalHostConfig.githubLookups(directory: directory)
    }
  }

  /// The listed PR for a checkout's branch while lookups are on, else one a host reports for a session there.
  func pullRequest(for row: WorktreeRow, repository: String?) -> PullRequestBadge? {
    if let repository, local?.repositorySettings.allowsGitHubLookups(for: repository) == false {
      return nil
    }
    if pullRequestOptIn == .on, let repository,
       let badge = pullRequests.badge(repository: repository, branch: row.branch)
    {
      return badge
    }
    return pullRequest(forCheckout: row.path)
  }
}
