import Foundation
import TamokClient
import TamokProtocol

/// Detailed pull request metadata for the right-side Pull Request Inspector (TAM-240).
/// Untrusted `gh pr view --json` output: every string is stripped of control characters and capped,
/// and only plain `https://` URLs are retained for explicit user clicks.
nonisolated struct PullRequestDetail: Equatable, Sendable {
  let number: Int
  let title: String
  let state: PullRequestBadge.State
  let url: URL?
  let baseRefName: String
  let headRefName: String
  let author: String?
  let commitCount: Int
  let additions: Int
  let deletions: Int
  let checks: [PullRequestCheckItem]
  /// Head commit the user is looking at; Merge passes it to `--match-head-commit` so a newer push is never merged.
  var headRefOid: String?

  var checkSummary: PullRequestCheckSummary {
    PullRequestCheckSummary(checks: checks)
  }

  /// Distinct GitHub Actions run IDs behind failing checks, capped for bounded log fetches and reruns.
  var failedRunIDs: [Int] {
    var seen = Set<Int>()
    return checks.filter { $0.outcome == .failed }.compactMap(\.runID).filter { seen.insert($0).inserted }
      .prefix(PullRequestActionLimits.maxRuns).map(\.self)
  }
}

/// One CI check run or commit status from `statusCheckRollup`.
nonisolated struct PullRequestCheckItem: Identifiable, Equatable, Sendable {
  enum Outcome: Equatable, Sendable {
    case passed
    case failed
    case pending
    case skipped
    case neutral

    var label: String {
      switch self {
      case .passed: "Passed"
      case .failed: "Failed"
      case .pending: "Pending"
      case .skipped: "Skipped"
      case .neutral: "Neutral"
      }
    }

    var badgeCheck: PullRequestBadge.Checks? {
      switch self {
      case .passed: .passing
      case .failed: .failing
      case .pending: .pending
      case .skipped, .neutral: nil
      }
    }
  }

  let id: String
  let name: String
  let detail: String?
  let outcome: Outcome
  let url: URL?
  /// GitHub Actions run ID parsed from a `https://github.com/<owner>/<repo>/actions/runs/<id>` details URL.
  var runID: Int?
}

/// Rollup counts and summary copy for the Checks card (for example "2 skipped, 8 successful").
nonisolated struct PullRequestCheckSummary: Equatable, Sendable {
  let passed: Int
  let failed: Int
  let pending: Int
  let skipped: Int
  let neutral: Int

  init(checks: [PullRequestCheckItem]) {
    var passed = 0
    var failed = 0
    var pending = 0
    var skipped = 0
    var neutral = 0
    for item in checks {
      switch item.outcome {
      case .passed: passed += 1
      case .failed: failed += 1
      case .pending: pending += 1
      case .skipped: skipped += 1
      case .neutral: neutral += 1
      }
    }
    self.passed = passed
    self.failed = failed
    self.pending = pending
    self.skipped = skipped
    self.neutral = neutral
  }

  var total: Int {
    passed + failed + pending + skipped + neutral
  }

  var overall: PullRequestBadge.Checks? {
    if failed > 0 {
      return .failing
    }
    if pending > 0 {
      return .pending
    }
    if passed > 0 {
      return .passing
    }
    return nil
  }

  var completionFraction: Double {
    guard total > 0 else { return 0 }
    return Double(passed + skipped + neutral) / Double(total)
  }

  var description: String {
    guard total > 0 else { return "No checks reported" }
    var parts: [String] = []
    if failed > 0 {
      parts.append("\(failed) failing")
    }
    if pending > 0 {
      parts.append("\(pending) pending")
    }
    if skipped > 0 {
      parts.append("\(skipped) skipped")
    }
    if neutral > 0 {
      parts.append("\(neutral) neutral")
    }
    if passed > 0 {
      parts.append("\(passed) successful")
    }
    return parts.joined(separator: ", ")
  }
}

/// Outcome of one `gh pr view` lookup.
nonisolated enum PullRequestDetailResponse: Equatable, Sendable {
  case found(PullRequestDetail)
  case notFound
  case failed
}

/// Pure JSON parser for `gh pr view --json ...`.
nonisolated enum PullRequestDetailParser {
  static let fields = [
    "number", "title", "state", "isDraft", "url", "baseRefName",
    "headRefName", "headRefOid", "author", "commits", "additions", "deletions", "statusCheckRollup",
  ].joined(separator: ",")

  private struct Payload: Decodable {
    var number: Int?
    var title: String?
    var state: String?
    var isDraft: Bool?
    var url: String?
    var baseRefName: String?
    var headRefName: String?
    var headRefOid: String?
    var author: Author?
    var commits: [CommitStub]?
    var additions: Int?
    var deletions: Int?
    var statusCheckRollup: [RollupItem]?
  }

  private struct Author: Decodable {
    var login: String?
    var name: String?
  }

  private struct CommitStub: Decodable {}

  private struct RollupItem: Decodable {
    var name: String?
    var context: String?
    var workflowName: String?
    var status: String?
    var state: String?
    var conclusion: String?
    var detailsUrl: String?
    var targetUrl: String?
  }

  static func parse(_ data: Data) -> PullRequestDetail? {
    guard let payload = try? JSONDecoder().decode(Payload.self, from: data),
          let number = payload.number, number > 0,
          let rawState = payload.state, !rawState.isEmpty
    else { return nil }
    let title = sanitize(payload.title, limit: 240) ?? "Pull Request #\(number)"
    let base = sanitize(payload.baseRefName, limit: 255) ?? ""
    let head = sanitize(payload.headRefName, limit: 255) ?? ""
    let author = sanitize(payload.author?.login, limit: 100) ?? sanitize(payload.author?.name, limit: 100)
    let checks = (payload.statusCheckRollup ?? []).prefix(PullRequestList.maxChecks).enumerated().map { index, item in
      parseCheck(item, index: index)
    }
    return PullRequestDetail(
      number: number,
      title: title,
      state: PullRequestList.badgeState(rawState, draft: payload.isDraft == true),
      url: PullRequestList.safeURL(payload.url).flatMap(URL.init(string:)),
      baseRefName: base,
      headRefName: head,
      author: author,
      commitCount: payload.commits?.count ?? 0,
      additions: max(0, payload.additions ?? 0),
      deletions: max(0, payload.deletions ?? 0),
      checks: checks,
      headRefOid: PullRequestActionValidation.commitSHA(payload.headRefOid)
    )
  }

  static func checkOutcome(conclusion: String?, state: String?, status: String?) -> PullRequestCheckItem.Outcome {
    if let conclusion = conclusion?.uppercased(), !conclusion.isEmpty {
      return outcomeFromConclusion(conclusion)
    }
    if let state = state?.uppercased(), !state.isEmpty {
      return outcomeFromState(state)
    }
    let activeStatuses: Set = ["QUEUED", "IN_PROGRESS", "WAITING", "REQUESTED", "PENDING"]
    return status.map { activeStatuses.contains($0.uppercased()) ? .pending : .neutral } ?? .neutral
  }

  static func isMissingPullRequest(stderr: Data) -> Bool {
    guard let text = String(bytes: stderr.prefix(4096), encoding: .utf8)?.lowercased() else { return false }
    return text.contains("no pull requests found")
  }

  private static func outcomeFromConclusion(_ value: String) -> PullRequestCheckItem.Outcome {
    switch value {
    case "SUCCESS": .passed
    case "SKIPPED": .skipped
    case "NEUTRAL": .neutral
    case "FAILURE", "TIMED_OUT", "STARTUP_FAILURE", "ACTION_REQUIRED", "CANCELLED", "STALE": .failed
    default: .pending
    }
  }

  private static func outcomeFromState(_ value: String) -> PullRequestCheckItem.Outcome {
    switch value {
    case "SUCCESS": .passed
    case "FAILURE", "ERROR": .failed
    case "PENDING", "EXPECTED": .pending
    default: .neutral
    }
  }

  private static func parseCheck(_ item: RollupItem, index: Int) -> PullRequestCheckItem {
    let rawName = item.name ?? item.context ?? "Check \(index + 1)"
    let name = sanitize(rawName, limit: 160) ?? "Check \(index + 1)"
    let workflow = sanitize(item.workflowName, limit: 120)
    let detail = workflow == name ? nil : workflow
    let outcome = checkOutcome(conclusion: item.conclusion, state: item.state, status: item.status)
    let link = PullRequestList.safeURL(item.detailsUrl ?? item.targetUrl).flatMap(URL.init(string:))
    return PullRequestCheckItem(
      id: "\(index)-\(name)", name: name, detail: detail, outcome: outcome, url: link,
      runID: PullRequestActionValidation.actionsRunID(from: link)
    )
  }

  private static func sanitize(_ text: String?, limit: Int) -> String? {
    guard let text else { return nil }
    let clean = VTSanitizer.plainText(String(text.prefix(limit)))
      .replacingOccurrences(of: "\n", with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return clean.isEmpty ? nil : clean
  }
}
