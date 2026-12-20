import Foundation

// MARK: - Inbox row details (TAM-39, TAM-16, TAM-32)

/// What an inbox row shows beyond the session itself: when the agent last did something, what it does
/// right now and the worktree's pull request. Every field is optional, and `SessionSummary.inboxRow` is
/// nil from hosts that predate it, so old and new apps and hosts keep decoding each other.
public struct InboxRow: Codable, Equatable, Hashable, Sendable {
  /// The `timestamp` of the last real user or assistant message (Claude: no `isMeta`, no `system` lines
  /// such as `away_summary`; Codex: the last line with a timestamp). Never the transcript's mtime: Claude
  /// Code appends metadata lines while idle.
  public var lastActivityAt: Date?
  /// One live line while the agent works or waits ("$ pnpm test", "awaiting permission · Run tests"),
  /// capped at `WireLimits.maxActivityCharacters`. Nil when idle.
  public var activityLine: String?
  /// The open, draft, merged or closed pull request for the session's branch. Nil when there is none,
  /// on a default branch, or when the host has no `gh`.
  public var pullRequest: PullRequestBadge?

  public init(lastActivityAt: Date? = nil, activityLine: String? = nil, pullRequest: PullRequestBadge? = nil) {
    self.lastActivityAt = lastActivityAt
    self.activityLine = activityLine
    self.pullRequest = pullRequest
  }

  /// True when nothing is set, so the host can send nil instead of an empty object.
  public var isEmpty: Bool {
    lastActivityAt == nil && activityLine == nil && pullRequest == nil
  }
}

public extension WireLimits {
  /// One row line: the activity line is cut here by the host and again by the app.
  static let maxActivityCharacters = 120
}

public extension SessionSummary {
  /// Convenience for builders: returns a copy with `inboxRow` set (nil when empty).
  func withInboxRow(_ row: InboxRow?) -> SessionSummary {
    var copy = self
    copy.inboxRow = (row?.isEmpty ?? true) ? nil : row
    return copy
  }
}
