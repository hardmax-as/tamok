import Foundation
import TamokProtocol

extension ClientConnection {
  /// Park, snooze, archive or unpark a session for every paired device (TAM-138). A host-state write: it passes the
  /// usual device, rate and audit checks, and never reaches the agent or its terminal.
  func handleParking(_ frame: ClientFrame) async {
    switch frame {
    case let .parkSession(requestId, sessionId, until):
      let detail = until.map { "snoozed until \($0.formatted(.iso8601))" } ?? "parked"
      await write(requestId: requestId, sessionId: sessionId, kind: .parkSession, byteCount: 0, detail: detail) {
        try await self.server.registry.park(sessionID: sessionId, until: until)
      }
    case let .unparkSession(requestId, sessionId):
      await write(requestId: requestId, sessionId: sessionId, kind: .unparkSession, byteCount: 0) {
        await self.server.registry.unpark(sessionID: sessionId)
      }
    case let .archiveSession(requestId, sessionId):
      await write(requestId: requestId, sessionId: sessionId, kind: .parkSession, byteCount: 0, detail: "archived") {
        try await self.server.registry.archive(sessionID: sessionId)
      }
    case let .renameSession(requestId, sessionId, title):
      let clean = SessionRename.sanitize(title)
      let detail = clean == nil ? "cleared" : "renamed"
      await write(
        requestId: requestId, sessionId: sessionId, kind: .renameSession,
        byteCount: clean?.utf8.count ?? 0, detail: detail
      ) {
        try await self.server.registry.rename(sessionID: sessionId, title: title)
      }
    case let .closeSession(requestId, sessionId, force):
      await write(
        requestId: requestId, sessionId: sessionId, kind: .closeSession,
        byteCount: 0, detail: force ? "forced" : "graceful"
      ) {
        try await self.server.registry.closeSession(sessionID: sessionId, force: force)
      }
    default:
      break
    }
  }
}
