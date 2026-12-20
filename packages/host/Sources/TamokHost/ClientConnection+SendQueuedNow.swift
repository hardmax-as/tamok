import Foundation
import TamokProtocol

extension ClientConnection {
  func handleQueue(_ frame: ClientFrame) async {
    switch frame {
    case let .sendQueuedNow(requestId, sessionId, terminalInstance):
      await handleSendQueuedNow(requestId: requestId, sessionId: sessionId, instance: terminalInstance, review: nil)
    case let .deliverReviewedQueue(requestId, sessionId, instance, review):
      await handleSendQueuedNow(requestId: requestId, sessionId: sessionId, instance: instance, review: review)
    default: return
    }
  }

  private func handleSendQueuedNow(requestId: String, sessionId: String, instance: UUID?, review: QueueReview?) async {
    await write(requestId: requestId, sessionId: sessionId, kind: .sendKey, byteCount: 0, detail: "send now") {
      guard let review else { throw SessionRegistry.queueChanged }
      try await self.checkKeyboardGrant(sessionId)
      try await self.server.registry.deliver(review, sessionID: sessionId, instance: instance)
    }
  }
}
