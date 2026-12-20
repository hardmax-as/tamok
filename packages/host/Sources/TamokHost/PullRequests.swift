import Foundation
import Synchronization
import TamokProtocol

/// The provider's single `gh pr view --json` response → cached PR badge and details (TAM-32, TAM-56).
/// gh's output is untrusted: capped by the caller, decoded with only the fields read, never logged.
public enum PullRequestParser {
  static let failing = PullRequestBadge.Checks.failingResults

  public static func badge(_ data: Data) -> PullRequestBadge? {
    guard let object = JSONLines.object(data),
          let number = (object["number"] as? NSNumber)?.intValue, number > 0,
          let stateName = object["state"] as? String
    else { return nil }
    let state: PullRequestBadge.State = switch stateName.uppercased() {
    case "OPEN": object["isDraft"] as? Bool == true ? .draft : .open
    case "MERGED": .merged
    case "CLOSED": .closed
    default: .unknown
    }
    let url = CICheckParser.safeURL(object["url"] as? String)
    let items = Array(((object["statusCheckRollup"] as? [[String: Any]]) ?? []).prefix(500))
    return PullRequestBadge(
      number: number, state: state, checks: checks(object["statusCheckRollup"]), url: url,
      title: (object["title"] as? String).map { String($0.prefix(240)) },
      failingCount: items.filter { PullRequestDetailParser.state($0) == .failing }.count,
      checkRuns: CICheckParser.parse(items), metadata: PullRequestMetadataParser.parse(object)
    )
  }

  /// Check runs and commit statuses alike (`PullRequestBadge.Checks.rollup`). Nil without checks.
  static func checks(_ rollup: Any?) -> PullRequestBadge.Checks? {
    guard let items = rollup as? [[String: Any]] else { return nil }
    return PullRequestBadge.Checks.rollup(items.prefix(500).lazy.map {
      PullRequestBadge.Checks.result(
        conclusion: $0["conclusion"] as? String, state: $0["state"] as? String, status: $0["status"] as? String
      )
    })
  }
}

/// PR badges per worktree branch from the GitHub CLI, cached for `ttl` (60 s). Rows never wait for gh:
/// `badge` answers synchronously from the cache (so the registry's merge has no suspension point) and
/// refreshes stale entries in the background, at most `maxConcurrent` at a time, calling `onChange`
/// when a badge changed. Default branches are skipped; without `gh` there are no badges. Nothing runs, and no
/// cached badge is shown, while `lookups` is off.
public final class PullRequestProvider: Sendable {
  static let defaultBranches: Set<String> = ["main", "master", "develop", "dev"]
  static let maxConcurrent = 2
  static let maxEntries = 256
  static let fields = "number,title,state,isDraft,url,statusCheckRollup"
    + ",body,labels,author,baseRefName,headRefName,reviewDecision"

  struct Key: Hashable {
    var cwd: String
    var branch: String
  }

  struct Entry {
    var badge: PullRequestBadge?
    var fetchedAt: Date
  }

  struct State {
    var cache: [Key: Entry] = [:]
    var inFlight: [Key: Task<Void, Never>] = [:]
    var onChange: (@Sendable () async -> Void)?
  }

  private let runner: any CommandRunner
  private let ghPath: String?
  private let ttl: TimeInterval
  private let now: @Sendable () -> Date
  private let state = Mutex(State())
  let lookups: GitHubLookups

  public init(
    runner: any CommandRunner,
    lookups: GitHubLookups,
    ghPath: String? = PullRequestProvider.findGh(),
    ttl: TimeInterval = 60,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.runner = runner
    self.lookups = lookups
    self.ghPath = ghPath
    self.ttl = ttl
    self.now = now
    // Turning lookups on fetches badges; turning them off removes the shown ones at once (the registry re-merges).
    lookups.observe { [weak self] _ in
      await self?.state.withLock { $0.onChange }?()
    }
  }

  /// gh in the usual install places (launchd's PATH has neither Homebrew directory).
  public static func findGh(
    isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
  ) -> String? {
    ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"].first(where: isExecutable)
  }

  /// Called after a background refresh changed a badge (the registry re-merges).
  public func setOnChange(_ handler: @escaping @Sendable () async -> Void) {
    state.withLock { $0.onChange = handler }
  }

  /// The cached badge for a worktree's branch (nil until the first fetch finishes). Starts a background
  /// refresh when the entry is missing or older than `ttl`.
  public func badge(cwd: String, branch: String?) -> PullRequestBadge? {
    guard let key = key(cwd: cwd, branch: branch) else { return nil }
    let time = now()
    return state.withLock { state in
      let entry = state.cache[key]
      let stale = entry.map { time.timeIntervalSince($0.fetchedAt) >= ttl } ?? true
      if stale, state.inFlight[key] == nil, state.inFlight.count < Self.maxConcurrent {
        state.inFlight[key] = Task { [weak self] in
          guard let self else { return }
          let before = entry?.badge
          let after = await refreshNow(cwd: cwd, branch: branch)
          let handler = self.state.withLock { $0.onChange }
          if after != before || entry == nil {
            await handler?()
          }
        }
      }
      return entry?.badge
    }
  }

  /// Fetches now and caches the result (also a "no PR" result).
  @discardableResult
  public func refreshNow(cwd: String, branch: String?) async -> PullRequestBadge? {
    guard let key = key(cwd: cwd, branch: branch), let ghPath else { return nil }
    let request = CommandRequest(
      ghPath, ["pr", "view", key.branch, "--json", Self.fields],
      timeout: .seconds(10),
      maxOutputBytes: 256 * 1024,
      environment: ["GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "NO_COLOR": "1"],
      currentDirectory: cwd
    )
    var badge: PullRequestBadge?
    if let result = try? await runner.run(request), result.status == 0, !result.truncated {
      badge = PullRequestParser.badge(result.stdout)
    }
    let time = now()
    state.withLock { state in
      if state.cache.count >= Self.maxEntries {
        state.cache.removeAll()
      }
      state.cache[key] = Entry(badge: badge, fetchedAt: time)
      state.inFlight[key] = nil
    }
    return badge
  }

  /// Waits for background refreshes (tests).
  func waitForRefreshes() async {
    while let task = state.withLock({ $0.inFlight.values.first }) {
      await task.value
    }
  }

  private func key(cwd: String, branch: String?) -> Key? {
    guard lookups.isAllowed, ghPath != nil, cwd.hasPrefix("/"), let branch, !branch.isEmpty, !branch.hasPrefix("-"),
          !Self.defaultBranches.contains(branch)
    else { return nil }
    return Key(cwd: cwd, branch: branch)
  }
}
