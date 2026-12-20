import Foundation
import TamokClient
import TamokProtocol

/// Active tab inside the top-bar Repo Activity Popover, matching the left-to-right toolbar pill order.
nonisolated enum RepoStatsTab: String, CaseIterable, Identifiable, Sendable {
  case issues
  case pullRequests
  case commits

  var id: String {
    rawValue
  }

  var title: String {
    switch self {
    case .issues: "Open Issues"
    case .pullRequests: "Open PRs"
    case .commits: "Commits"
    }
  }
}

/// Sanitized local commit item parsed from `git log`.
nonisolated struct RepoCommitItem: Identifiable, Equatable, Sendable {
  let id: String
  let shortHash: String
  let subject: String
  let author: String
  let relativeDate: String
}

/// Sanitized GitHub issue label parsed from `gh issue list`.
nonisolated struct RepoIssueLabel: Identifiable, Equatable, Sendable {
  let id: String
  let name: String
  let colorHex: String?
}

/// Sanitized GitHub issue item parsed from `gh issue list`.
nonisolated struct RepoIssueItem: Identifiable, Equatable, Sendable {
  let id: Int
  let number: Int
  let title: String
  let url: URL?
  let state: String
  let labels: [RepoIssueLabel]
}

/// Open/draft PR entry derived from `workspace.pullRequests` without duplicate polling.
nonisolated struct RepoOpenPullRequestItem: Identifiable, Equatable, Sendable {
  let id: Int
  let number: Int
  let branch: String
  let badge: PullRequestBadge
  let url: URL?
}

/// Count of open issues returned by a capped `gh issue list` query.
nonisolated enum RepoIssueCount: Equatable, Sendable {
  case exact(Int)
  case atLeast(Int)

  var formatted: String {
    switch self {
    case let .exact(count): RepoStatsFormatter.compactCount(count)
    case let .atLeast(limit): "\(RepoStatsFormatter.compactCount(limit))+"
    }
  }
}

/// Compact human-readable count formatter for toolbar pills (`12`, `842`, `5.1k`, `125k`, `1.2M`).
nonisolated enum RepoStatsFormatter {
  static func compactCount(_ rawCount: Int) -> String {
    let count = max(0, rawCount)
    if count < 1000 {
      return "\(count)"
    }
    if count < 100_000 {
      let tenths = Int((Double(count) / 100.0).rounded())
      if tenths >= 1000 {
        return "100k"
      }
      let whole = tenths / 10
      let frac = tenths % 10
      return frac == 0 ? "\(whole)k" : "\(whole).\(frac)k"
    }
    if count < 1_000_000 {
      let thousands = Int((Double(count) / 1000.0).rounded())
      if thousands >= 1000 {
        return "1M"
      }
      return "\(thousands)k"
    }
    let tenths = Int((Double(count) / 100_000.0).rounded())
    let whole = tenths / 10
    let frac = tenths % 10
    return frac == 0 ? "\(whole)M" : "\(whole).\(frac)M"
  }
}

/// Pure parsers and sanitizers for untrusted local Git and GitHub CLI output.
nonisolated enum RepoStatsParsers {
  static let commitLogFormat = "%H%x1f%h%x1f%s%x1f%an%x1f%ar%x1e"
  static let issueFields = "number,title,url,state,labels"
  static let maxIssues = 15
  static let issueCountLimit = 100

  private struct IssueNumberStub: Decodable {
    var number: Int?
  }

  private struct RawIssue: Decodable {
    var number: Int?
    var title: String?
    var url: String?
    var state: String?
    var labels: [RawLabel]?
  }

  private struct RawLabel: Decodable {
    var name: String?
    var color: String?
  }

  static func parseHeadSHA(_ data: Data) -> String? {
    guard let raw = String(bytes: data.prefix(128), encoding: .utf8) else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard (7 ... 64).contains(trimmed.count), trimmed.allSatisfy(\.isHexDigit) else { return nil }
    return trimmed
  }

  static func parseCommitCount(_ data: Data) -> Int? {
    guard let raw = String(bytes: data.prefix(64), encoding: .utf8) else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let count = Int(trimmed), count >= 0 else { return nil }
    return count
  }

  static func parseCommits(_ data: Data, limit: Int = 10) -> [RepoCommitItem] {
    guard let text = String(bytes: data, encoding: .utf8) else { return [] }
    var items: [RepoCommitItem] = []
    for record in text.split(separator: "\u{1e}", omittingEmptySubsequences: true) where items.count < limit {
      let fields = record.split(separator: "\u{1f}", omittingEmptySubsequences: false)
      guard fields.count >= 5 else { continue }
      let fullHash = sanitizeSingleLine(String(fields[0]), limit: 64)
      let shortHash = sanitizeSingleLine(String(fields[1]), limit: 12)
      let subject = sanitizeSingleLine(String(fields[2]), limit: 140)
      let author = sanitizeSingleLine(String(fields[3]), limit: 60)
      let relativeDate = sanitizeSingleLine(String(fields[4]), limit: 40)
      guard !fullHash.isEmpty, !shortHash.isEmpty else { continue }
      items.append(RepoCommitItem(
        id: fullHash,
        shortHash: shortHash,
        subject: subject.isEmpty ? "(no commit message)" : subject,
        author: author,
        relativeDate: relativeDate
      ))
    }
    return items
  }

  static func parseIssueCount(_ data: Data, limit: Int = issueCountLimit) -> RepoIssueCount? {
    guard let items = try? JSONDecoder().decode([IssueNumberStub].self, from: data) else { return nil }
    let validCount = items.count { ($0.number ?? 0) > 0 }
    return validCount >= limit ? .atLeast(limit) : .exact(validCount)
  }

  static func parseIssues(_ data: Data, limit: Int = maxIssues) -> [RepoIssueItem]? {
    guard let items = try? JSONDecoder().decode([RawIssue].self, from: data) else { return nil }
    var result: [RepoIssueItem] = []
    for item in items.prefix(limit) {
      guard let number = item.number, number > 0 else { continue }
      let title = sanitizeSingleLine(item.title ?? "", limit: 200)
      let state = sanitizeSingleLine(item.state ?? "OPEN", limit: 24).uppercased()
      let url = PullRequestList.safeURL(item.url).flatMap(URL.init(string:))
      let labels = parseLabels(item.labels ?? [])
      result.append(RepoIssueItem(
        id: number,
        number: number,
        title: title.isEmpty ? "Issue #\(number)" : title,
        url: url,
        state: state,
        labels: labels
      ))
    }
    return result
  }

  static func openPullRequests(from badges: [String: PullRequestBadge]?) -> [RepoOpenPullRequestItem] {
    guard let badges else { return [] }
    var byNumber: [Int: RepoOpenPullRequestItem] = [:]
    for (branch, badge) in badges where badge.state == .open || badge.state == .draft {
      let safeBranch = sanitizeSingleLine(branch, limit: 120)
      let url = PullRequestList.safeURL(badge.url).flatMap(URL.init(string:))
      if byNumber[badge.number] == nil {
        byNumber[badge.number] = RepoOpenPullRequestItem(
          id: badge.number, number: badge.number, branch: safeBranch, badge: badge, url: url
        )
      }
    }
    return byNumber.values.sorted { $0.number > $1.number }
  }

  static func sanitizeSingleLine(_ text: String, limit: Int) -> String {
    let stripped = VTSanitizer.plainText(String(text.prefix(limit * 2)))
    let flattened = stripped.unicodeScalars.map { scalar -> Character in
      if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) {
        return " "
      }
      return Character(scalar)
    }
    let collapsed = String(flattened).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return String(collapsed.prefix(limit))
  }

  private static func parseLabels(_ raw: [RawLabel]) -> [RepoIssueLabel] {
    var labels: [RepoIssueLabel] = []
    for entry in raw.prefix(3) {
      let name = sanitizeSingleLine(entry.name ?? "", limit: 32)
      guard !name.isEmpty else { continue }
      let hex = entry.color.flatMap(validHexColor)
      labels.append(RepoIssueLabel(id: name, name: name, colorHex: hex))
    }
    return labels
  }

  private static func validHexColor(_ value: String) -> String? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard trimmed.count == 6, trimmed.allSatisfy(\.isHexDigit) else { return nil }
    return trimmed
  }
}
