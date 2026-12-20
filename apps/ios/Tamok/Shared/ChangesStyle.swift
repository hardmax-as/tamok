import Foundation
import SwiftUI
import TamokClient
import TamokProtocol

/// Texts, colours and symbols for the Changes tab (TAM-23), in the session palette.
enum ChangesStyle {
  /// The one-letter git status: M, A, D, R, C, T, U (untracked), ! (conflicted).
  static func letter(_ status: ChangedFile.Status) -> String {
    switch status {
    case .modified: "M"
    case .added: "A"
    case .deleted: "D"
    case .renamed: "R"
    case .copied: "C"
    case .typeChanged: "T"
    case .untracked: "U"
    case .conflicted: "!"
    case .unknown: "?"
    }
  }

  static func label(_ status: ChangedFile.Status) -> String {
    switch status {
    case .modified: "Modified"
    case .added: "Added"
    case .deleted: "Deleted"
    case .renamed: "Renamed"
    case .copied: "Copied"
    case .typeChanged: "Type changed"
    case .untracked: "New"
    case .conflicted: "Conflicted"
    case .unknown: "Changed"
    }
  }

  static func color(_ status: ChangedFile.Status) -> Color {
    switch status {
    case .added, .untracked: Palette.working
    case .deleted: Palette.failed
    case .conflicted: Palette.needsYou
    case .modified, .renamed, .copied, .typeChanged, .unknown: Palette.glacier
    }
  }

  /// "↑2 ↓1 origin/main"; "level with origin/main" when both are zero.
  static func comparison(_ value: BranchComparison) -> String {
    if value.ahead == 0, value.behind == 0 {
      return "level with \(value.ref)"
    }
    return "↑\(value.ahead) ↓\(value.behind) \(value.ref)"
  }

  static func comparisonAccessibility(_ value: BranchComparison) -> String {
    "\(value.ahead) ahead, \(value.behind) behind \(value.ref)"
  }

  /// "3 changed files"; "300 of 412 changed files shown" when the host capped the list.
  static func dirty(_ changes: WorktreeChanges) -> String {
    let total = changes.totalFiles
    if total == 0 {
      return "No changes"
    }
    let noun = total == 1 ? "changed file" : "changed files"
    return changes.files.count < total ? "\(changes.files.count) of \(total) \(noun) shown" : "\(total) \(noun)"
  }

  /// The Whole PR header (TAM-54): "feat/x → origin/main".
  static func wholePullRequestBase(_ diff: BranchDiff) -> String {
    "\(diff.branch ?? "HEAD") → \(diff.baseRef)"
  }

  /// "3 commits · 2 files since 9c41e07d2b6a"; "300 of 412 files" when the host capped the list.
  static func wholePullRequestSummary(_ diff: BranchDiff) -> String {
    let since = "since \(diff.mergeBase)"
    guard diff.commits > 0 || diff.totalFiles > 0 else { return "No commits \(since)" }
    let commits = diff.commits == 1 ? "1 commit" : "\(diff.commits) commits"
    let noun = diff.totalFiles == 1 ? "file" : "files"
    let files = diff.files.count < diff.totalFiles
      ? "\(diff.files.count) of \(diff.totalFiles) \(noun)"
      : "\(diff.totalFiles) \(noun)"
    return "\(commits) · \(files) \(since)"
  }

  /// "+12 −3" for the row; empty when unknown.
  static func counts(_ file: ChangedFile) -> String {
    guard let added = file.additions, let removed = file.deletions else { return "" }
    return "+\(added) −\(removed)"
  }

  @ViewBuilder static func checkImage(_ state: PullRequestCheck.State) -> some View {
    switch state {
    case .passing: ElvCheckMark(.passing)
    case .failing: ElvCheckMark(.failing)
    case .pending: ElvCheckMark(.pending)
    case .skipped: Image(systemName: "minus.circle").foregroundStyle(Palette.idle)
    case .unknown: Image(systemName: "questionmark.circle").foregroundStyle(Palette.idle)
    }
  }

  static func checkLabel(_ state: PullRequestCheck.State) -> String {
    switch state {
    case .passing: "passing"
    case .failing: "failing"
    case .pending: "running"
    case .skipped: "skipped"
    case .unknown: "unknown"
    }
  }

  /// Why Commit and Push are off, or nil when they are not blocked.
  static func blockReason(_ changes: WorktreeChanges) -> String? {
    if changes.conflicted {
      return "This worktree has conflicts. Resolve them on the Mac before you commit or push."
    }
    if let operation = changes.operation {
      return "A \(operation) is in progress. Finish it on the Mac before you commit or push."
    }
    return nil
  }
}
