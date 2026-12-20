import Foundation
import TamokClient

/// Scope shown in the Mac Workspace Changes / Diff inspector.
nonisolated enum WorktreeDiffScope: String, CaseIterable, Identifiable, Equatable, Sendable {
  case workingTree
  case branch

  var id: String {
    rawValue
  }

  var title: String {
    switch self {
    case .workingTree: "Working Tree"
    case .branch: "Branch"
    }
  }
}

/// Git change status displayed as a compact badge in the Changes inspector.
nonisolated enum WorktreeDiffStatus: String, Equatable, Sendable {
  case modified = "M"
  case added = "A"
  case deleted = "D"
  case renamed = "R"
  case untracked = "?"

  var accessibilityName: String {
    switch self {
    case .modified: "Modified"
    case .added: "Added"
    case .deleted: "Deleted"
    case .renamed: "Renamed"
    case .untracked: "Untracked"
    }
  }
}

/// Hard safety limits keeping large diffs and repositories responsive and bounded.
nonisolated struct WorktreeDiffLimits: Equatable, Sendable {
  let maxFiles: Int
  let maxDiffBytes: Int
  let maxDiffLines: Int
  let maxLineCharacters: Int
  let commandTimeout: Duration

  static let `default` = Self(
    maxFiles: 200,
    maxDiffBytes: 256 * 1024,
    maxDiffLines: 2000,
    maxLineCharacters: 2000,
    commandTimeout: .seconds(10)
  )
}

/// One changed file entry listed in the Changes inspector.
nonisolated struct WorktreeDiffFile: Identifiable, Equatable, Sendable {
  let path: String
  let displayPath: String
  let originalPath: String?
  let displayOriginalPath: String?
  let status: WorktreeDiffStatus
  var additions: Int?
  var deletions: Int?
  let isStaged: Bool
  let isUnstaged: Bool
  var isBinary: Bool

  var id: String {
    path
  }
}

/// One parsed row in a unified diff view.
nonisolated struct WorktreeDiffLine: Identifiable, Equatable, Sendable {
  enum Kind: Equatable, Sendable {
    case hunk
    case added
    case removed
    case context
    case meta
  }

  let id: Int
  let kind: Kind
  let text: String
  let oldLine: Int?
  let newLine: Int?

  /// Target line for staging an inline review comment when the user clicks this diff row.
  func commentTarget(for displayPath: String) -> InspectorCommentTarget? {
    let side = commentAnchor?.side
    return switch kind {
    case .added:
      InspectorCommentTarget(path: displayPath, line: newLine, snippet: "+ \(text)", side: side)
    case .removed:
      InspectorCommentTarget(path: displayPath, line: oldLine, snippet: "- \(text)", side: side)
    case .context:
      InspectorCommentTarget(path: displayPath, line: newLine ?? oldLine, snippet: text, side: side)
    case .hunk, .meta:
      nil
    }
  }
}

/// Parsed unified diff for a single file, scrubbed and capped.
nonisolated struct WorktreeParsedDiff: Equatable, Sendable {
  let lines: [WorktreeDiffLine]
  let truncated: Bool
  let truncationNotice: String?
  let isBinary: Bool
  let isSymlink: Bool
  let symlinkTarget: String?
  let oldSymlinkTarget: String?
}

/// Renderable content for the currently selected file in the Changes inspector.
nonisolated enum WorktreeFileDiffContent: Equatable, Sendable {
  case loading
  case unified(WorktreeParsedDiff)
  case binary(size: Int64?)
  case symlink(target: String, oldTarget: String?, escapesRoot: Bool)
  case empty
  case refused(String)
}

/// Summary of changed files for one worktree and diff scope.
nonisolated struct WorktreeDiffSummary: Equatable, Sendable {
  let scope: WorktreeDiffScope
  let branch: String?
  let baseRef: String?
  let mergeBase: String?
  let unborn: Bool
  let files: [WorktreeDiffFile]
  let totalFiles: Int
  let truncatedFiles: Bool
}

/// Untrusted-input scrubber and path/ref validator for Git output and worktree files.
nonisolated enum WorktreeDiffScrubber {
  static func decodeUTF8Lossy(_ bytes: Data) -> String {
    String(bytes: bytes, encoding: .utf8) ?? String(bytes: bytes, encoding: .isoLatin1) ?? ""
  }

  static func scrubSingleLine(_ text: String, limit: Int = 512) -> String {
    let plain = VTSanitizer.plainText(text)
    let flat = plain
      .replacingOccurrences(of: "\r\n", with: " ")
      .replacingOccurrences(of: "\n", with: " ")
      .replacingOccurrences(of: "\r", with: " ")
      .replacingOccurrences(of: "\t", with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return String(flat.prefix(max(1, limit)))
  }

  /// Strips ANSI escape sequences and control characters while preserving tabs cleanly.
  static func scrubDiffLine(_ text: String, limit: Int = WorktreeDiffLimits.default.maxLineCharacters) -> String {
    let plain = VTSanitizer.plainText(text)
    let single = plain
      .replacingOccurrences(of: "\r", with: "")
      .replacingOccurrences(of: "\n", with: "")
    if single.count <= limit {
      return single
    }
    return String(single.prefix(limit)) + "…"
  }

  static func isSafeRelativePath(_ path: String) -> Bool {
    guard !path.isEmpty, path.utf8.count <= 1024, !path.hasPrefix("/"),
          !path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
    else { return false }
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    return !parts.contains { $0 == ".." || $0 == "." || $0.isEmpty }
  }

  /// Plain branch or ref name check before passing any user-configured base ref to git.
  static func isPlainBranchName(_ name: String) -> Bool {
    guard !name.isEmpty, name.count <= 255, !name.hasPrefix("-"), !name.hasPrefix("/"),
          !name.hasSuffix("/"), !name.hasSuffix(".lock"), !name.contains(".."),
          !name.contains("@{"), !name.contains("//")
    else { return false }
    let forbidden = Set(" ~^:?*[\\")
    return !name.unicodeScalars.contains { $0.value < 0x21 || $0.value == 0x7F }
      && !name.contains(where: forbidden.contains)
  }
}
