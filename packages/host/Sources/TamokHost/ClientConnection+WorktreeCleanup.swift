#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation
import TamokProtocol

// MARK: - Remote worktree cleanup

extension ClientConnection {
  /// Stable opaque gate/audit key per target worktree path (never logs the raw filesystem path).
  static func worktreeCleanupGateKey(for path: String) -> String {
    let digest = SHA256.hash(data: Data(path.utf8))
    let prefix = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    return "worktree:\(prefix)"
  }

  /// `ClientFrame.readWorktreeCleanup`: scans cataloged Git worktrees on demand, emits `worktreeCleanup`,
  /// then one `writeResult`. Never polls in the background and never audited.
  func readWorktreeCleanup(requestId: String) async {
    let requestId = String(requestId.prefix(128))
    guard await server.devices.contains(id: deviceId) else {
      let error = WireError(code: .unauthorized, message: "This device was unpaired")
      outbox.yield(.writeResult(requestId: requestId, error: error))
      return
    }
    guard let reposSource = server.repos else {
      let error = WireError(code: .notSupported, message: "This host does not track repositories.")
      outbox.yield(.writeResult(requestId: requestId, error: error))
      return
    }
    if await reposSource.latest == nil {
      await reposSource.poll()
    }
    let repos = await reposSource.latest?.catalog.repos ?? []
    let sessions = await server.registry.sessions
    let report = await server.worktreeCleanup.scan(repos: repos, sessions: sessions)
    outbox.yield(.worktreeCleanup(requestId: requestId, report: report))
    outbox.yield(.writeResult(requestId: requestId, error: nil))
  }

  /// `ClientFrame.removeWorktree`: audited, rate-limited explicit removal of one cataloged non-main worktree.
  func removeWorktree(
    requestId: String,
    repositoryRoot: String,
    path: String,
    confirmDirty: Bool
  ) async {
    let repoRoot = String(repositoryRoot.prefix(WireLimits.maxPathCharacters))
    let targetPath = String(path.prefix(WireLimits.maxPathCharacters))
    let detail = confirmDirty ? "force-dirty" : "clean"
    await write(
      requestId: requestId,
      sessionId: Self.worktreeCleanupGateKey(for: targetPath),
      kind: .removeWorktree,
      byteCount: 0,
      detail: detail
    ) {
      guard let reposSource = self.server.repos else {
        throw WireError(code: .notSupported, message: "This host does not track repositories.")
      }
      if await reposSource.latest == nil {
        await reposSource.poll()
      }
      let repos = await reposSource.latest?.catalog.repos ?? []
      let sessions = await self.server.registry.sessions
      try await self.server.worktreeCleanup.remove(
        repositoryRoot: repoRoot,
        path: targetPath,
        confirmDirty: confirmDirty,
        repos: repos,
        sessions: sessions
      )
      await reposSource.poll()
    }
  }
}
