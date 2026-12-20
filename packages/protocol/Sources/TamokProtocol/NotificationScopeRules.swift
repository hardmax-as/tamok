import Foundation

/// Per-scope notification override for a repository, worktree, or session/tab.
/// Absent means inherit from the enclosing scope (`session -> worktree -> repo -> global`).
public enum NotificationScopeMode: String, Codable, Sendable, CaseIterable, Equatable, Hashable {
  /// Notify on approvals, questions, failures, and Done (even when global Done or tier is narrower).
  case all
  /// Notify only on approvals, questions, and failures (suppresses Done alerts).
  case needsYouOnly
  /// Suppress every alert in this scope.
  case muted

  public var title: String {
    switch self {
    case .all: "All alerts (incl. Done)"
    case .needsYouOnly: "Needs you only"
    case .muted: "Muted"
    }
  }

  public var shortTitle: String {
    switch self {
    case .all: "All + Done"
    case .needsYouOnly: "Needs you"
    case .muted: "Muted"
    }
  }
}

public extension NotificationPreferences {
  /// Matches a stored session rule key against a live host `sessionId`.
  /// Supports exact match plus safe suffix match (`keeper_<name>` or `zmx:<name>`) so local tabs
  /// armed by raw rosta/mux session name match the host's discovered session before its next poll.
  static func matchesSessionIdentifier(_ ruleKey: String, sessionId: String) -> Bool {
    if ruleKey == sessionId {
      return true
    }
    if !ruleKey.contains("/"), ruleKey.count >= 4,
       sessionId.hasSuffix("_" + ruleKey) || sessionId.hasSuffix(":" + ruleKey)
    {
      return true
    }
    if !sessionId.contains("/"), sessionId.count >= 4,
       ruleKey.hasSuffix("_" + sessionId) || ruleKey.hasSuffix(":" + sessionId)
    {
      return true
    }
    return false
  }

  /// True when `targetPath` equals `rulePath` or lies inside it.
  static func matchesPathPrefix(_ rulePath: String, targetPath: String) -> Bool {
    let normalizedRule = normalizedRepoPath(rulePath)
    let normalizedTarget = normalizedRepoPath(targetPath)
    if normalizedRule == normalizedTarget {
      return true
    }
    return normalizedRule != "/" && normalizedTarget.hasPrefix(normalizedRule + "/")
  }

  /// Most specific path rule matching `targetPath` (longest matching prefix wins).
  static func bestPathRule(
    for targetPath: String,
    in rules: [String: NotificationScopeMode]
  ) -> NotificationScopeMode? {
    guard !rules.isEmpty else { return nil }
    let normalizedTarget = normalizedRepoPath(targetPath)
    var bestLength = -1
    var bestMode: NotificationScopeMode?
    for (rawPath, mode) in rules {
      let normalizedRule = normalizedRepoPath(rawPath)
      if normalizedRule == normalizedTarget
        || (normalizedRule != "/" && normalizedTarget.hasPrefix(normalizedRule + "/")),
        normalizedRule.count > bestLength
      {
        bestLength = normalizedRule.count
        bestMode = mode
      }
    }
    return bestMode
  }
}
