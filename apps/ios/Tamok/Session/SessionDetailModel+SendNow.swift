import Foundation
import TamokClient
import TamokProtocol

extension SessionDetailModel {
  struct QueueConfirmation: Equatable {
    let review: QueueReview
    let instance: UUID?
    let messages: [String]
  }

  var queuedCount: Int {
    hostEntries.count { $0.kind == .queued }
  }

  private var currentQueue: QueueConfirmation? {
    guard let session, session.state == .working, session.pendingPermission == nil,
          capabilities.contains(.sendQueuedNow), isLive, !isSendingNow, requiredUpdate == nil,
          let review = session.queueReview else { return nil }
    let waiting = hostEntries.filter { $0.kind == .queued }
    guard QueueReview(turn: review.turn, entries: waiting) == review else { return nil }
    return QueueConfirmation(review: review, instance: session.terminalInstance, messages: waiting.map(\.text))
  }

  var canSendQueuedNow: Bool {
    currentQueue != nil
  }

  var sendNowMessage: String {
    guard let confirmation = queueConfirmation else { return "" }
    let count = confirmation.messages.count
    let action = count == 1 ? "this message" : "these \(count) messages"
    return "Stop the current turn and send \(action)?\n\n" + confirmation.messages.joined(separator: "\n\n")
  }

  func requestSendNow() {
    guard let currentQueue else { return }
    queueConfirmation = currentQueue
    confirmingSendNow = true
  }

  func sendQueuedNow() async {
    confirmingSendNow = false
    guard let confirmed = queueConfirmation else { return }
    queueConfirmation = nil
    guard currentQueue == confirmed, let client else {
      errorMessage = "The queue or session changed. Review the waiting messages again."
      return
    }
    isSendingNow = true
    defer { isSendingNow = false }
    do {
      try await client.sendQueuedNow(
        sessionId: sessionId,
        review: confirmed.review,
        terminalInstance: confirmed.instance
      )
      errorMessage = nil
    } catch {
      errorMessage = error.message
    }
  }
}
