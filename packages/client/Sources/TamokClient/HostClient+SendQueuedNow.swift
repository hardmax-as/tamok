import Foundation
import TamokProtocol

/// Send now on a queued message (TAM-184, SendQueuedNow.swift).
public extension HostClient {
  func sendQueuedNow(
    sessionId _: String,
    review _: QueueReview,
    terminalInstance _: UUID?
  ) async throws(ConnectionError) {
    throw .notConnected
  }
}

public extension ConnectionHostClient {
  func sendQueuedNow(sessionId: String, review: QueueReview, terminalInstance: UUID?) async throws(ConnectionError) {
    try await connection.sendQueuedNow(sessionId: sessionId, review: review, terminalInstance: terminalInstance)
  }
}

extension HostConnection {
  /// One request to consume the reviewed queue on the source that owns it.
  func sendQueuedNow(
    sessionId: String,
    review: QueueReview,
    terminalInstance: UUID? = nil
  ) async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(
      .deliverReviewedQueue(requestId: id, sessionId: sessionId, terminalInstance: terminalInstance, review: review),
      pending: PendingWrite(id: id, sessionId: sessionId, kind: .sendQueuedNow, startedAt: now())
    )
  }
}
