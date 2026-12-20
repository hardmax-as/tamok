import Foundation

/// Unified or side-by-side presentation of one file diff.
nonisolated enum DiffLayoutMode: String, CaseIterable, Identifiable, Sendable {
  case unified
  case split

  var id: String {
    rawValue
  }

  var title: String {
    switch self {
    case .unified: "Unified"
    case .split: "Split"
    }
  }
}

/// One row of a side-by-side diff: a full-width hunk/meta header, or an old/new pair of code lines.
nonisolated struct SplitDiffRow: Identifiable, Equatable, Sendable {
  let id: Int
  let header: WorktreeDiffLine?
  let left: WorktreeDiffLine?
  let right: WorktreeDiffLine?

  /// Line IDs on this row, used to scroll to find matches and hunks.
  var lineIDs: [Int] {
    [header?.id, left?.id, right?.id].compactMap(\.self)
  }
}

/// Pairs each run of removed lines with the run of added lines that follows it, GitHub-style.
nonisolated enum SplitDiffPairing {
  static func rows(_ lines: [WorktreeDiffLine]) -> [SplitDiffRow] {
    var rows: [SplitDiffRow] = []
    rows.reserveCapacity(lines.count)
    var removed: [WorktreeDiffLine] = []
    var added: [WorktreeDiffLine] = []

    func flush() {
      for offset in 0 ..< max(removed.count, added.count) {
        let left = offset < removed.count ? removed[offset] : nil
        let right = offset < added.count ? added[offset] : nil
        let id = left?.id ?? right?.id ?? rows.count
        rows.append(SplitDiffRow(id: id, header: nil, left: left, right: right))
      }
      removed.removeAll(keepingCapacity: true)
      added.removeAll(keepingCapacity: true)
    }

    for line in lines {
      switch line.kind {
      case .removed:
        if !added.isEmpty {
          flush()
        }
        removed.append(line)
      case .added:
        added.append(line)
      case .context:
        flush()
        rows.append(SplitDiffRow(id: line.id, header: nil, left: line, right: line))
      case .hunk, .meta:
        flush()
        rows.append(SplitDiffRow(id: line.id, header: line, left: nil, right: nil))
      }
    }
    flush()
    return rows
  }
}

/// Case-insensitive find over the visible diff text, with wrap-around next/previous.
nonisolated enum DiffFind {
  static let maxQueryCharacters = 200

  /// IDs of lines whose text contains `query` (case- and diacritic-insensitive), in display order.
  static func matches(_ query: String, in lines: [WorktreeDiffLine]) -> [Int] {
    let needle = String(query.prefix(maxQueryCharacters))
    guard !needle.isEmpty else { return [] }
    return lines.filter {
      $0.text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }.map(\.id)
  }

  static func step(from current: Int?, count: Int, forward: Bool) -> Int? {
    guard count > 0 else { return nil }
    guard let current else { return forward ? 0 : count - 1 }
    return ((current + (forward ? 1 : -1)) % count + count) % count
  }
}

/// `]` / `[` hunk navigation over hunk header line IDs.
nonisolated enum DiffHunkNavigation {
  static func hunkIDs(_ lines: [WorktreeDiffLine]) -> [Int] {
    lines.filter { $0.kind == .hunk }.map(\.id)
  }

  /// The next (or previous) hunk header after `current`, wrapping around; nil when the diff has no hunks.
  static func target(from current: Int?, hunks: [Int], forward: Bool) -> Int? {
    guard let first = hunks.first, let last = hunks.last else { return nil }
    guard let current else { return forward ? first : last }
    if forward {
      return hunks.first { $0 > current } ?? first
    }
    return hunks.last { $0 < current } ?? last
  }
}

/// Which side of a diff a review comment is anchored to, so an old line 5 and a new line 5 never collide.
nonisolated enum DiffCommentSide: String, Equatable, Sendable {
  case old
  case new
}

nonisolated extension WorktreeDiffLine {
  /// Side and line number a review comment on this row is pinned to.
  var commentAnchor: (side: DiffCommentSide, line: Int)? {
    switch kind {
    case .added: newLine.map { (.new, $0) }
    case .removed: oldLine.map { (.old, $0) }
    case .context: newLine.map { (.new, $0) } ?? oldLine.map { (.old, $0) }
    case .hunk, .meta: nil
    }
  }
}

/// A file counts as reviewed only while its change shape stays the same; a new edit clears the mark.
nonisolated struct DiffReviewFingerprint: Hashable, Sendable {
  let status: WorktreeDiffStatus
  let additions: Int?
  let deletions: Int?
  let isStaged: Bool
  let isUnstaged: Bool

  init(_ file: WorktreeDiffFile) {
    status = file.status
    additions = file.additions
    deletions = file.deletions
    isStaged = file.isStaged
    isUnstaged = file.isUnstaged
  }
}
