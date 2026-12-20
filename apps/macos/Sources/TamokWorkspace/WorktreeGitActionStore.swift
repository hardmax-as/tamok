import Foundation
import Observation

/// Observable coordinator for explicit Commit, Push, and Open PR actions in the Changes inspector.
@Observable
final class WorktreeGitActionStore {
  private(set) var root: String?
  private(set) var status: WorktreeGitStatus?
  private(set) var busyAction: String?
  var commitMessage = ""
  var stageAll = true
  private(set) var lastOutcome: WorktreeGitActions.ActionOutcome?
  private(set) var errorMessage: String?

  func load(root: String?) async {
    if self.root != root {
      self.root = root
      commitMessage = ""
      lastOutcome = nil
      errorMessage = nil
    }
    guard let root else {
      status = nil
      return
    }
    let loaded = await WorktreeGitActions.readStatusAsync(root: root)
    guard self.root == root else { return }
    status = loaded
    if let loaded, loaded.stagedCount > 0, loaded.unstagedCount == 0, loaded.untrackedCount == 0 {
      stageAll = false
    } else {
      stageAll = true
    }
  }

  func commit(onRefresh: @escaping () async -> Void) async {
    guard let root, busyAction == nil else { return }
    let message = commitMessage
    let shouldStageAll = stageAll
    busyAction = "Committing…"
    errorMessage = nil
    lastOutcome = nil
    defer { busyAction = nil }
    do {
      let outcome = try await WorktreeGitActions.commitAsync(root: root, message: message, stageAll: shouldStageAll)
      guard self.root == root else { return }
      commitMessage = ""
      lastOutcome = outcome
      await load(root: root)
      await onRefresh()
    } catch {
      errorMessage = error.localizedDescription
    }
  }

  func push(allowProtectedBranch: Bool = false, onRefresh: @escaping () async -> Void) async {
    guard let root, let status, let branch = status.branch, busyAction == nil else { return }
    let hasUpstream = status.upstream != nil
    busyAction = "Pushing…"
    errorMessage = nil
    lastOutcome = nil
    defer { busyAction = nil }
    do {
      let outcome = try await WorktreeGitActions.pushAsync(
        root: root, branch: branch, hasUpstream: hasUpstream, allowProtectedBranch: allowProtectedBranch
      )
      guard self.root == root else { return }
      lastOutcome = outcome
      await load(root: root)
      await onRefresh()
    } catch {
      errorMessage = error.localizedDescription
    }
  }

  func openPullRequest(
    title: String, body: String, baseBranch: String?, draft: Bool, onRefresh: @escaping () async -> Void
  ) async -> Bool {
    guard let root, busyAction == nil else { return false }
    busyAction = "Opening PR…"
    errorMessage = nil
    lastOutcome = nil
    defer { busyAction = nil }
    do {
      let outcome = try await WorktreeGitActions.createPullRequestAsync(
        root: root, title: title, body: body, baseBranch: baseBranch, draft: draft
      )
      guard self.root == root else { return false }
      lastOutcome = outcome
      await load(root: root)
      await onRefresh()
      return true
    } catch {
      errorMessage = error.localizedDescription
      return false
    }
  }

  func dismissBanner() {
    lastOutcome = nil
    errorMessage = nil
  }
}

nonisolated extension WorktreeGitActions {
  static func defaultBranch(root: String) -> String? {
    let raw = WorktreeDiffGit.run(root: root, arguments: ["symbolic-ref", "--quiet", "refs/remotes/origin/HEAD"])
      .flatMap { String(data: $0.data, encoding: .utf8) }?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let prefix = "refs/remotes/origin/"
    guard let raw, raw.hasPrefix(prefix) else { return nil }
    let name = String(raw.dropFirst(prefix.count))
    return name.isEmpty ? nil : name
  }

  static func isProtectedBranch(_ branch: String, defaultBranch: String?) -> Bool {
    ["main", "master"].contains(branch) || (defaultBranch != nil && branch == defaultBranch)
  }

  static func configuredMergeRef(root: String, branch: String) -> String? {
    let raw = WorktreeDiffGit.run(root: root, arguments: ["config", "--get", "branch.\(branch).merge"])
      .flatMap { String(data: $0.data, encoding: .utf8) }?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return raw?.isEmpty == false ? raw : nil
  }
}

nonisolated struct PorcelainV2Parser {
  private var branch: String?
  private var isDetachedHead = false
  private var upstream: String?
  private var ahead = 0
  private var behind = 0
  private var staged = 0
  private var unstaged = 0
  private var untracked = 0

  mutating func consume(_ line: Substring) {
    if line.hasPrefix("# ") {
      consumeHeader(line)
    } else if line.hasPrefix("1 ") || line.hasPrefix("2 ") {
      consumeTracked(line)
    } else if line.hasPrefix("u ") {
      staged += 1
      unstaged += 1
    } else if line.hasPrefix("? ") {
      untracked += 1
    }
  }

  private mutating func consumeHeader(_ line: Substring) {
    if line.hasPrefix("# branch.head ") {
      let head = String(line.dropFirst("# branch.head ".count))
      if head == "(detached)" {
        isDetachedHead = true
      } else if !head.isEmpty {
        branch = head
      }
    } else if line.hasPrefix("# branch.upstream ") {
      let value = String(line.dropFirst("# branch.upstream ".count))
      if !value.isEmpty {
        upstream = value
      }
    } else if line.hasPrefix("# branch.ab ") {
      let parts = line.dropFirst("# branch.ab ".count).split(separator: " ")
      if parts.count == 2 {
        ahead = Int(parts[0].dropFirst()) ?? 0
        behind = Int(parts[1].dropFirst()) ?? 0
      }
    }
  }

  private mutating func consumeTracked(_ line: Substring) {
    let parts = line.split(separator: " ", maxSplits: 3)
    guard parts.count >= 2, parts[1].count == 2 else { return }
    let xy = Array(parts[1])
    if xy[0] != "." {
      staged += 1
    }
    if xy[1] != "." {
      unstaged += 1
    }
  }

  func finish(hasRemote: Bool, latestCommitSubject: String?) -> WorktreeGitStatus {
    WorktreeGitStatus(
      branch: branch, isDetachedHead: isDetachedHead, upstream: upstream,
      aheadCount: ahead, behindCount: behind, stagedCount: staged, unstagedCount: unstaged,
      untrackedCount: untracked, hasRemote: hasRemote, latestCommitSubject: latestCommitSubject
    )
  }
}
