import Foundation
import TamokClient
import TamokProtocol

/// Uncommitted line counts for one checkout, from `git diff --numstat HEAD`.
nonisolated struct LineChanges: Equatable, Sendable {
  var added = 0
  var removed = 0

  var isEmpty: Bool {
    added == 0 && removed == 0
  }

  /// Binary files report "-" and count as zero lines. Malformed lines are skipped.
  static func parse(numstat data: Data) -> LineChanges {
    var result = LineChanges()
    for line in data.split(separator: UInt8(ascii: "\n")) {
      let fields = line.split(separator: UInt8(ascii: "\t"), maxSplits: 2, omittingEmptySubsequences: false)
      guard fields.count == 3 else { continue }
      let added = String(bytes: fields[0], encoding: .utf8).flatMap { Int($0) } ?? 0
      let removed = String(bytes: fields[1], encoding: .utf8).flatMap { Int($0) } ?? 0
      result.added = saturating(result.added, added)
      result.removed = saturating(result.removed, removed)
    }
    return result
  }

  private static func saturating(_ total: Int, _ value: Int) -> Int {
    let value = max(0, value)
    return total > Int.max - value ? Int.max : total + value
  }

  /// Fixed, read-only invocation. External diff drivers and text conversion filters never run.
  @concurrent static func read(path: String) async -> LineChanges? {
    LocalCommand.read("/usr/bin/git", [
      "--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
      "-C", path, "diff", "--numstat", "--no-ext-diff", "--no-textconv", "--no-renames", "HEAD", "--",
    ]).map(parse(numstat:))
  }
}

/// One checkout under a repository heading. `title` drops a shared branch prefix inside its group.
struct WorktreeRow: Equatable, Identifiable {
  let path: String
  let branch: String?
  let isDefault: Bool
  let title: String

  var id: String {
    path
  }

  var folderName: String {
    URL(fileURLWithPath: path).lastPathComponent
  }

  /// The folder line is omitted when it repeats the visible title or a slash-to-separator form of the branch.
  var showsFolderName: Bool {
    guard folderName != title, folderName != branch else { return false }
    if let branch {
      let lowerFolder = folderName.lowercased()
      let lowerBranch = branch.lowercased()
      if lowerFolder == lowerBranch.replacingOccurrences(of: "/", with: "-")
        || lowerFolder == lowerBranch.replacingOccurrences(of: "/", with: "_")
      {
        return false
      }
    }
    return true
  }
}

/// Default checkout first, followed by ungrouped rows and collapsible prefix sections (`>= 2` branches sharing a
/// `<prefix>/` segment) interleaved in alphabetical order.
struct WorktreeGroup: Equatable, Identifiable {
  let prefix: String?
  let rows: [WorktreeRow]

  var id: String {
    if let prefix {
      return "prefix:" + prefix
    }
    return "ungrouped:" + (rows.first?.path ?? "")
  }
}

enum WorktreeGrouping {
  private enum Entry {
    case single(WorktreeRow)
    case prefixed(String, [WorktreeRow])

    var sortKey: String {
      switch self {
      case let .single(row): row.title
      case let .prefixed(prefix, _): prefix
      }
    }

    var isPrefixed: Bool {
      if case .prefixed = self {
        return true
      }
      return false
    }
  }

  static func groups(_ trees: [WorktreeEntry]) -> [WorktreeGroup] {
    var byPrefix: [String: [WorktreeEntry]] = [:]
    for tree in trees where !tree.isMain {
      if let prefix = prefix(of: tree.branch) {
        byPrefix[prefix, default: []].append(tree)
      }
    }
    let shared = byPrefix.filter { $0.value.count >= 2 }
    let grouped = Set(shared.values.joined().map(\.path))

    let defaults = trees.filter(\.isMain).map { row($0, title: $0.branch) }
      .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    var items: [Entry] = trees.filter { !$0.isMain && !grouped.contains($0.path) }
      .map { .single(row($0, title: $0.branch)) }
    for (prefix, prefixTrees) in shared {
      let rows = prefixTrees.map { tree in
        row(tree, title: tree.branch.map { String($0.dropFirst(prefix.count + 1)) })
      }
      .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
      items.append(.prefixed(prefix, rows))
    }
    items.sort { lhs, rhs in
      let order = lhs.sortKey.localizedStandardCompare(rhs.sortKey)
      if order != .orderedSame {
        return order == .orderedAscending
      }
      return lhs.isPrefixed && !rhs.isPrefixed
    }

    var result: [WorktreeGroup] = []
    var pendingUngrouped = defaults
    for item in items {
      switch item {
      case let .single(row):
        pendingUngrouped.append(row)
      case let .prefixed(prefix, rows):
        if !pendingUngrouped.isEmpty {
          result.append(WorktreeGroup(prefix: nil, rows: pendingUngrouped))
          pendingUngrouped = []
        }
        result.append(WorktreeGroup(prefix: prefix, rows: rows))
      }
    }
    if !pendingUngrouped.isEmpty {
      result.append(WorktreeGroup(prefix: nil, rows: pendingUngrouped))
    }
    return result
  }

  /// The text before the first slash, when both sides are non-empty.
  static func prefix(of branch: String?) -> String? {
    guard let branch, let slash = branch.firstIndex(of: "/"), slash != branch.startIndex,
          branch.index(after: slash) != branch.endIndex else { return nil }
    return String(branch[..<slash])
  }

  private static func row(_ tree: WorktreeEntry, title: String?) -> WorktreeRow {
    WorktreeRow(
      path: tree.path, branch: tree.branch, isDefault: tree.isMain,
      title: title ?? URL(fileURLWithPath: tree.path).lastPathComponent
    )
  }
}

/// Human-readable disk footprint formatting for worktree storage summaries (`TAM-248`).
nonisolated enum WorktreeStorageFormatter {
  static func bytes(_ count: UInt64) -> String {
    let clamped = Int64(min(count, UInt64(Int64.max)))
    return WorkspaceLocale.fileBytes(clamped)
  }
}

/// On-demand snapshot of one Git worktree's disk usage, dirty state, PR status, and live activity (`TAM-248`).
nonisolated struct WorktreeStorageItem: Identifiable, Equatable, Sendable {
  let id: String
  let repositoryRoot: String
  let repositoryName: String
  let path: String
  let branch: String?
  let isMainCheckout: Bool
  let diskBytes: UInt64
  let lastActivity: Date?
  /// `nil` means Git status could not be checked; treated conservatively as requiring extra confirmation.
  let dirtyFileCount: Int?
  let pullRequest: PullRequestBadge?
  let activeAgents: [AgentIdentity.Mark]
  let hasLiveTerminal: Bool

  var displayName: String {
    branch ?? URL(fileURLWithPath: path).lastPathComponent
  }

  var hasActiveAgent: Bool {
    !activeAgents.isEmpty
  }

  var isDirty: Bool {
    dirtyFileCount.map { $0 > 0 } ?? true
  }

  var dirtyStatusUnknown: Bool {
    dirtyFileCount == nil
  }

  var isMergedPR: Bool {
    pullRequest?.state == .merged
  }

  /// Non-nil whenever deletion is refused by a hard safety invariant.
  var deletionBlockReason: String? {
    if isMainCheckout {
      return "The default checkout cannot be deleted."
    }
    if hasActiveAgent {
      return "Stop the running agent in this worktree before deleting it."
    }
    if hasLiveTerminal {
      return "Close open terminals in this worktree before deleting it."
    }
    return nil
  }

  var canDelete: Bool {
    deletionBlockReason == nil
  }

  var requiresDirtyConfirmation: Bool {
    canDelete && isDirty
  }

  var formattedSize: String {
    WorktreeStorageFormatter.bytes(diskBytes)
  }
}
