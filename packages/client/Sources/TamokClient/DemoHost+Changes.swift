import Foundation
import TamokProtocol

/// The demo host's Changes tab and commit box (TAM-23), with the real host's rules: only listed files, a
/// message, the second confirmation on the default branch; a commit moves the files out of the list and the
/// branch one commit ahead, a push brings the upstream level.
extension DemoHost {
  static let notAWorktree = WireError(code: .notSupported, message: "This session's folder is not a git worktree.")

  func handleReadPullRequest(requestId: String, sessionId: String) async {
    await emit(.pullRequestDetails(
      requestId: requestId,
      sessionId: sessionId,
      badge: sessions[sessionId]?.inboxRow?.pullRequest
    ))
    await emit(.writeResult(requestId: requestId, error: nil))
  }

  func handleChanges(_ frame: ClientFrame) async {
    switch frame {
    case let .readChanges(requestId, sessionId):
      guard let worktree = worktrees[sessionId] else {
        return await emit(.writeResult(requestId: requestId, error: Self.notAWorktree))
      }
      await emit(.changes(worktree.changes(sessionId: sessionId, at: Date())))
      await emit(.writeResult(requestId: requestId, error: nil))
    case let .readDiff(requestId, sessionId, path):
      guard let lines = worktrees[sessionId]?.diffs[path],
            worktrees[sessionId]?.files.contains(where: { $0.path == path }) == true
      else {
        let error = WireError(code: .unknownSession, message: "This file has no changes any more.")
        return await emit(.writeResult(requestId: requestId, error: error))
      }
      await emit(.fileDiff(FileDiff(sessionId: sessionId, path: path, lines: lines)))
      await emit(.writeResult(requestId: requestId, error: nil))
    case let .readBranchDiff(requestId, sessionId):
      guard let worktree = worktrees[sessionId] else {
        return await emit(.writeResult(requestId: requestId, error: Self.notAWorktree))
      }
      guard !worktree.isDefaultBranch else {
        let message = "This is the default branch: there is no pull request to compare it with."
        return await emit(.writeResult(requestId: requestId, error: WireError(code: .refused, message: message)))
      }
      await emit(.branchDiff(worktree.branchDiff(sessionId: sessionId, at: Date())))
      await emit(.writeResult(requestId: requestId, error: nil))
    case .commit, .commitFiles, .push:
      await handleCommitBox(frame)
    default:
      break
    }
  }

  /// Commit and Push, each only from its own tap.
  private func handleCommitBox(_ frame: ClientFrame) async {
    switch frame {
    case let .commit(requestId, sessionId, message, paths, confirm):
      await finish(requestId, sessionId) { worktree throws(WireError) in
        try worktree.commit(message: message, paths: paths, confirm: confirm)
      }
    case let .commitFiles(requestId, sessionId, message, files, confirm):
      await finish(requestId, sessionId) { worktree throws(WireError) in
        try worktree.commit(message: message, files: files, confirm: confirm)
      }
    case let .push(requestId, sessionId, confirm):
      await finish(requestId, sessionId) { worktree throws(WireError) in try worktree.push(confirm: confirm) }
    default:
      break
    }
  }

  private func finish(
    _ requestId: String,
    _ sessionId: String,
    _ change: (inout DemoWorktree) throws(WireError) -> Void
  )
    async
  {
    guard var worktree = worktrees[sessionId] else {
      return await emit(.writeResult(requestId: requestId, error: Self.notAWorktree))
    }
    do {
      try change(&worktree)
    } catch {
      return await emit(.writeResult(requestId: requestId, error: error))
    }
    worktrees[sessionId] = worktree
    await emit(.changes(worktree.changes(sessionId: sessionId, at: Date())))
    await emit(.writeResult(requestId: requestId, error: nil))
  }
}

nonisolated extension DemoWorktree {
  mutating func commit(message: String, paths: [String], confirm: Bool) throws(WireError) {
    guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw WireError(code: .refused, message: "Write a commit message first.")
    }
    guard !paths.isEmpty, paths.allSatisfy({ path in files.contains { $0.path == path } }) else {
      throw WireError(code: .refused, message: "Tick at least one changed file.")
    }
    guard confirm || !isDefaultBranch else {
      throw WireError(code: .needsConfirmation, message: "You are about to commit to \(branch). Confirm to go ahead.")
    }
    files.removeAll { paths.contains($0.path) }
    let subject = message.split(whereSeparator: \.isNewline).first.map(String.init) ?? message
    head = CommitSummary(hash: String(format: "%07x", UInt32.random(in: 0 ... 0xFFFFFFF)), subject: subject)
    upstream?.ahead += 1
    defaultBranch?.ahead += 1
  }

  /// As a real host: refused when a file no longer has the version the user saw. Nothing in the demo edits a file.
  mutating func commit(message: String, files: [CommitFile], confirm: Bool) throws(WireError) {
    guard files.allSatisfy({ $0.version == Self.version }) else {
      throw WireError(code: .refused, message: "A file changed since you saw it. Look at it again, then commit.")
    }
    try commit(message: message, paths: files.map(\.path), confirm: confirm)
  }

  mutating func push(confirm: Bool) throws(WireError) {
    guard confirm || !isDefaultBranch else {
      throw WireError(code: .needsConfirmation, message: "This pushes to \(branch). Confirm to push.")
    }
    upstream?.ahead = 0
    if pullRequest != nil {
      pullRequest?.checks = .pending
    }
  }
}
