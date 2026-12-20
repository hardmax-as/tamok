import Foundation

/// One Git worktree discovered on a paired host for on-demand storage inspection and remote cleanup.
public struct WorktreeCleanupItem: Codable, Equatable, Hashable, Identifiable, Sendable {
  public var id: String
  public var repositoryRoot: String
  public var repositoryName: String
  public var path: String
  public var branch: String?
  public var isMainCheckout: Bool
  public var diskBytes: UInt64
  public var lastActivity: Date?
  /// Count of modified, staged, or untracked entries from `git status --porcelain=v1`. Nil if status failed.
  public var dirtyFileCount: Int?
  public var pullRequest: PullRequestBadge?
  /// Active agent kinds running inside this worktree (for example `["claude"]`).
  public var activeAgentNames: [String]
  public var hasLiveTerminal: Bool

  public init(
    id: String,
    repositoryRoot: String,
    repositoryName: String,
    path: String,
    branch: String?,
    isMainCheckout: Bool,
    diskBytes: UInt64,
    lastActivity: Date?,
    dirtyFileCount: Int?,
    pullRequest: PullRequestBadge? = nil,
    activeAgentNames: [String] = [],
    hasLiveTerminal: Bool = false
  ) {
    self.id = id
    self.repositoryRoot = repositoryRoot
    self.repositoryName = repositoryName
    self.path = path
    self.branch = branch
    self.isMainCheckout = isMainCheckout
    self.diskBytes = diskBytes
    self.lastActivity = lastActivity
    self.dirtyFileCount = dirtyFileCount
    self.pullRequest = pullRequest
    self.activeAgentNames = activeAgentNames
    self.hasLiveTerminal = hasLiveTerminal
  }

  public var hasActiveAgent: Bool {
    !activeAgentNames.isEmpty
  }

  /// True when the worktree has uncommitted/untracked files or its Git status could not be verified.
  public var isDirty: Bool {
    dirtyFileCount.map { $0 > 0 } ?? true
  }

  public var isMerged: Bool {
    pullRequest?.state == .merged
  }

  /// Safe to delete without losing uncommitted work or interrupting a session: non-main, clean, merged, idle.
  public var isSafeToClean: Bool {
    !isMainCheckout && !hasActiveAgent && !hasLiveTerminal && dirtyFileCount == 0 && isMerged
  }

  /// Whether deletion is allowed (still requires confirmation, and an extra confirmation when dirty).
  public var canDelete: Bool {
    !isMainCheckout && !hasActiveAgent && !hasLiveTerminal
  }

  public var deletionBlockReason: String? {
    if isMainCheckout {
      return "Default checkout cannot be deleted."
    }
    if hasActiveAgent {
      return "Stop the running agent before deleting this worktree."
    }
    if hasLiveTerminal {
      return "Close open terminals in this worktree before deleting it."
    }
    return nil
  }

  public var displayBranch: String {
    if let branch, !branch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return branch
    }
    return URL(fileURLWithPath: path).lastPathComponent
  }
}

/// Snapshot of cataloged Git worktrees and their bounded disk usage returned by `ClientFrame.readWorktreeCleanup`.
public struct WorktreeCleanupReport: Codable, Equatable, Sendable {
  public static let maxItems = 120

  public var items: [WorktreeCleanupItem]
  public var scannedAt: Date
  public var truncated: Bool

  public init(items: [WorktreeCleanupItem], scannedAt: Date, truncated: Bool = false) {
    self.items = items
    self.scannedAt = scannedAt
    self.truncated = truncated
  }

  public var totalDiskBytes: UInt64 {
    items.reduce(0) { $0 &+ $1.diskBytes }
  }

  public var safeToCleanItems: [WorktreeCleanupItem] {
    items.filter(\.isSafeToClean)
  }

  public var safeToCleanBytes: UInt64 {
    safeToCleanItems.reduce(0) { $0 &+ $1.diskBytes }
  }

  public var otherRemovableItems: [WorktreeCleanupItem] {
    items.filter { $0.canDelete && !$0.isSafeToClean }
  }

  public var protectedItems: [WorktreeCleanupItem] {
    items.filter { !$0.canDelete }
  }

  /// Caps untrusted strings and item counts so both host and client enforce the same bounds.
  public func sanitized() -> WorktreeCleanupReport {
    let capped = items.prefix(Self.maxItems).map { item -> WorktreeCleanupItem in
      var copy = item
      copy.id = String(item.id.prefix(WireLimits.maxPathCharacters))
      copy.repositoryRoot = String(item.repositoryRoot.prefix(WireLimits.maxPathCharacters))
      copy.repositoryName = String(item.repositoryName.prefix(256))
      copy.path = String(item.path.prefix(WireLimits.maxPathCharacters))
      copy.branch = item.branch.map { String($0.prefix(256)) }
      copy.activeAgentNames = Array(item.activeAgentNames.prefix(8).map { String($0.prefix(64)) })
      if var badge = item.pullRequest {
        badge.metadata = nil
        badge.checkRuns = nil
        badge.title = badge.title.map { WireLimits.truncate($0, to: WireLimits.maxPreviewCharacters) }
        copy.pullRequest = badge
      }
      return copy
    }
    return WorktreeCleanupReport(
      items: capped,
      scannedAt: scannedAt,
      truncated: truncated || items.count > Self.maxItems
    )
  }
}
