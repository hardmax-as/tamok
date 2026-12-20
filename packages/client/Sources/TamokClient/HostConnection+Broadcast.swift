import Foundation
import TamokProtocol

public extension HostConnection {
  /// Sends once on the current transport. No enqueue or replay on reconnect.
  func broadcast(_ text: String, sessionId: String, revision: UUID, liveID: UUID) async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(
      .broadcastText(requestId: id, sessionId: sessionId, revision: revision, text: text),
      id: id,
      pending: nil,
      expectedLiveID: liveID
    )
  }
}

public extension HostClient {
  func broadcast(_: String, sessionId _: String, revision _: UUID, liveID _: UUID) async throws(ConnectionError) {
    throw .notConnected
  }
}

public extension ConnectionHostClient {
  func broadcast(_ text: String, sessionId: String, revision: UUID, liveID: UUID) async throws(ConnectionError) {
    try await connection.broadcast(text, sessionId: sessionId, revision: revision, liveID: liveID)
  }
}
