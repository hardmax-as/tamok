import Foundation
import TamokProtocol

extension HostStore {
  func keepWorktreeCleanupReply(_ frame: ServerFrame) {
    guard case let .worktreeCleanup(id, report) = frame else { return }
    if worktreeCleanupReplies.count >= 8 {
      worktreeCleanupReplies.removeAll()
    }
    worktreeCleanupReplies[String(id.prefix(128))] = report.sanitized()
  }

  func takeWorktreeCleanupReply(_ id: String) -> WorktreeCleanupReport? {
    worktreeCleanupReplies.removeValue(forKey: id)
  }
}

public extension HostConnection {
  /// Scans cataloged Git worktrees on this host on demand. Never runs in the background.
  func readWorktreeCleanup() async throws(ConnectionError) -> WorktreeCleanupReport {
    let id = Self.requestId()
    try await write(.readWorktreeCleanup(requestId: id), id: id, pending: nil, extraTimeout: .seconds(30))
    guard let report = await store.takeWorktreeCleanupReply(id) else {
      throw .server(WireError(code: .adapterFailed, message: "The host did not return a worktree report."))
    }
    return report
  }

  /// Explicitly removes one cataloged non-main Git worktree after user confirmation.
  func removeWorktree(repositoryRoot: String, path: String, confirmDirty: Bool) async throws(ConnectionError) {
    let id = Self.requestId()
    let frame = ClientFrame.removeWorktree(
      requestId: id,
      repositoryRoot: repositoryRoot,
      path: path,
      confirmDirty: confirmDirty
    )
    try await write(frame, id: id, pending: nil, extraTimeout: .seconds(25))
  }
}

public extension HostClient {
  func readWorktreeCleanup() async throws(ConnectionError) -> WorktreeCleanupReport {
    throw .server(WireError(code: .notSupported, message: "This host does not support remote worktree cleanup."))
  }

  func removeWorktree(repositoryRoot _: String, path _: String, confirmDirty _: Bool) async throws(ConnectionError) {
    throw .server(WireError(code: .notSupported, message: "This host does not support remote worktree cleanup."))
  }
}

public extension ConnectionHostClient {
  func readWorktreeCleanup() async throws(ConnectionError) -> WorktreeCleanupReport {
    try await connection.readWorktreeCleanup()
  }

  func removeWorktree(repositoryRoot: String, path: String, confirmDirty: Bool) async throws(ConnectionError) {
    try await connection.removeWorktree(repositoryRoot: repositoryRoot, path: path, confirmDirty: confirmDirty)
  }
}
