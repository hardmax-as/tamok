import Foundation
import TamokProtocol

/// The Changes tab and commit box (TAM-23). `readChanges` and `readDiff` are reads: no write gate, no audit,
/// an answer frame and then one `writeResult`. `commit`, `commitFiles` and `push` are writes: rate-limited, audited
/// (`AuditEntry.Kind.commit`/`.push`, never the message or paths), a fresh `changes` frame, one `writeResult`.
extension ClientConnection {
  func handleChanges(_ frame: ClientFrame) async {
    switch frame {
    case let .readPullRequest(id, sessionId):
      await readPullRequest(requestId: id, sessionId: sessionId)
    case let .readChanges(requestId, sessionId):
      await read(requestId: requestId) {
        try await .changes(self.server.changes.changes(for: self.changesSession(sessionId)))
      }
    case let .readDiff(requestId, sessionId, path):
      await read(requestId: requestId) {
        let diff = try await self.server.changes.diff(for: self.changesSession(sessionId), path: path)
        return Self.diffFrame(diff)
      }
    case let .readBranchDiff(requestId, sessionId):
      await read(requestId: requestId) {
        let diff = try await self.server.changes.branchDiff(for: self.changesSession(sessionId))
        return Self.branchDiffFrame(diff)
      }
    case let .commit(requestId, sessionId, message, paths, confirm):
      await write(requestId: requestId, sessionId: sessionId, kind: .commit, byteCount: message.utf8.count) {
        let session = try await self.changesSession(sessionId)
        try await self.server.changes.commit(
          for: session, message: message, paths: paths, confirmDefaultBranch: confirm
        )
        await self.sendFreshChanges(session)
      }
    case let .commitFiles(requestId, sessionId, message, files, confirm):
      await write(requestId: requestId, sessionId: sessionId, kind: .commit, byteCount: message.utf8.count) {
        let session = try await self.changesSession(sessionId)
        guard Set(files.map(\.path)).count == files.count else {
          throw WorktreeWriter.refused("The file list is not valid.")
        }
        let versions = Dictionary(files.map { ($0.path, $0.version) }, uniquingKeysWith: { first, _ in first })
        try await self.server.changes.commit(
          for: session, message: message, paths: files.map(\.path), versions: versions, confirmDefaultBranch: confirm
        )
        await self.sendFreshChanges(session)
      }
    case let .push(requestId, sessionId, confirm):
      await write(requestId: requestId, sessionId: sessionId, kind: .push, byteCount: 0) {
        let session = try await self.changesSession(sessionId)
        try await self.server.changes.push(for: session, confirmDefaultBranch: confirm)
        await self.sendFreshChanges(session)
      }
    default:
      break
    }
  }

  func changesSession(_ sessionId: String) async throws -> SessionSummary {
    guard let session = await server.registry.session(sessionId) else {
      throw SourceError.unknownSession(sessionId)
    }
    return session
  }

  private func read(requestId: String, answer: () async throws -> ServerFrame) async {
    let requestId = String(requestId.prefix(128))
    do {
      try await outbox.yield(answer())
      outbox.yield(.writeResult(requestId: requestId, error: nil))
    } catch {
      outbox.yield(.writeResult(requestId: requestId, error: Self.wireError(error)))
    }
  }

  /// After a commit or push the tab shows the new state without asking. A failed read here is not the
  /// write's failure.
  private func sendFreshChanges(_ session: SessionSummary) async {
    if let changes = try? await server.changes.changes(for: session) {
      outbox.yield(.changes(changes))
    }
  }

  /// One frame under `WireLimits.maxFrameBytes`: lines dropped from the end (and marked truncated) until it fits.
  static func diffFrame(_ diff: FileDiff) -> ServerFrame {
    var diff = diff
    let budget = WireLimits.maxFrameBytes - 1024
    while !diff.lines.isEmpty, (encode(.fileDiff(diff))?.utf8.count ?? .max) > budget {
      diff.lines.removeLast(max(1, diff.lines.count / 8))
      diff.truncated = true
    }
    return .fileDiff(diff)
  }

  /// The same for a whole PR: lines dropped from the last file that still has some, every file stays listed.
  static func branchDiffFrame(_ diff: BranchDiff) -> ServerFrame {
    var diff = diff
    let budget = WireLimits.maxFrameBytes - 1024
    while (encode(.branchDiff(diff))?.utf8.count ?? .max) > budget,
          let last = diff.files.lastIndex(where: { !$0.lines.isEmpty })
    {
      let count = diff.files[last].lines.count
      diff.files[last].lines.removeLast(max(1, min(count, diff.lineCount / 8)))
      diff.truncated = true
    }
    // Hundreds of very long paths alone: the list is cut too (`totalFiles` still counts them).
    while (encode(.branchDiff(diff))?.utf8.count ?? .max) > budget, !diff.files.isEmpty {
      diff.files.removeLast(max(1, diff.files.count / 8))
      diff.truncated = true
    }
    return .branchDiff(diff)
  }
}
