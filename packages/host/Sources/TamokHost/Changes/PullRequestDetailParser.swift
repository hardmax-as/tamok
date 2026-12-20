import Foundation
import TamokProtocol

/// `gh pr view <branch> --json number,title,state,isDraft,url,baseRefName,statusCheckRollup` →
/// `PullRequestDetail` for the Changes tab header (TAM-23). Shares the badge's state and CI rules
/// (`PullRequestParser`); adds the title, base branch and each check by name. gh's output is untrusted:
/// capped by the caller, only these fields read, never logged. Verified against gh 2.102.0
/// (packages/host/Tests/TamokHostTests/Fixtures/real/gh/pr-view.json).
public enum PullRequestDetailParser {
  public static let fields = "number,title,state,isDraft,url,baseRefName,statusCheckRollup"

  public static func detail(_ data: Data) -> PullRequestDetail? {
    guard let badge = PullRequestParser.badge(data), let object = JSONLines.object(data) else { return nil }
    let title = WireLimits.truncate((object["title"] as? String) ?? "", to: WireLimits.maxPreviewCharacters)
    let base = (object["baseRefName"] as? String).map { String($0.prefix(256)) }
    return PullRequestDetail(
      number: badge.number,
      title: title,
      state: badge.state,
      checks: badge.checks,
      checkRuns: checkRuns(object["statusCheckRollup"]),
      baseBranch: base,
      url: badge.url
    )
  }

  /// Failing first, then pending, then passing and skipped; by name within each group.
  static func checkRuns(_ rollup: Any?) -> [PullRequestCheck] {
    guard let items = rollup as? [[String: Any]] else { return [] }
    let checks = items.prefix(500).compactMap { item -> PullRequestCheck? in
      // CheckRun has `name`, StatusContext has `context`.
      guard let name = (item["name"] as? String) ?? (item["context"] as? String), !name.isEmpty else { return nil }
      return PullRequestCheck(name: WireLimits.truncate(name, to: 80), state: state(item))
    }
    let order: [PullRequestCheck.State: Int] = [.failing: 0, .pending: 1, .unknown: 2, .passing: 3, .skipped: 4]
    return Array(checks.sorted { lhs, rhs in
      let (left, right) = (order[lhs.state] ?? 9, order[rhs.state] ?? 9)
      return left == right ? lhs.name < rhs.name : left < right
    }.prefix(WireLimits.maxPullRequestChecks))
  }

  static func state(_ item: [String: Any]) -> PullRequestCheck.State {
    let conclusion = (item["conclusion"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    let value = (conclusion ?? item["state"] as? String ?? item["status"] as? String ?? "").uppercased()
    if value == "SKIPPED" || value == "NEUTRAL" {
      return .skipped
    }
    if value == "SUCCESS" {
      return .passing
    }
    if PullRequestParser.failing.contains(value) {
      return .failing
    }
    return value.isEmpty ? .unknown : .pending
  }
}
