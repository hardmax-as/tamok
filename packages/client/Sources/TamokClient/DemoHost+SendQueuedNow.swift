import Foundation
import TamokProtocol

/// Send now in the demo (TAM-184): a working Claude session with one message waiting in its queue, which Send now
/// hands to the agent as an ordinary message, as Claude Code does with `ctrl+x ctrl+s`.
public extension DemoHost {
  static let queuedDemoText = "Also list the breaking changes first."

  /// Debug demo (`-TamokDemoQueued <session>`): the session works and one message waits in its queue.
  func queueDemoMessage(on sessionId: String) async {
    guard sessions[sessionId] != nil else { return }
    let entry = TranscriptEntry(
      id: UUID().uuidString, role: .user, text: Self.queuedDemoText, timestamp: Date(), kind: .queued
    )
    transcripts[sessionId, default: []].append(entry)
    await update(sessionId) {
      $0.queueReview = QueueReview(turn: UUID(), entries: transcripts[sessionId] ?? [])
      $0.state = .working
      $0.capabilities.formUnion([.sendText, .sendKeys, .readTranscript, .sendQueuedNow])
      $0.preview = "Writing the release notes"
    }
    if subscribed.contains(sessionId) {
      await emit(.transcript(sessionId: sessionId, entries: [entry], replace: false))
    }
  }
}

extension DemoHost {
  func handleSendQueuedNow(requestId: String, sessionId: String, instance: UUID?, review: QueueReview?) async {
    let entries = transcripts[sessionId] ?? []
    guard let review, let session = sessions[sessionId], session.capabilities.contains(.sendQueuedNow),
          session.state == .working, session.pendingPermission == nil, session.terminalInstance == instance,
          session.queueReview == review, QueueReview(turn: review.turn, entries: entries) == review
    else {
      return await emit(.writeResult(requestId: requestId, error: WireError(
        code: .refused, message: "Review the current queue before sending.", noSessionInput: true
      )))
    }
    // Commit the delivery on this actor before publishing a receipt or suspending.
    sessions[sessionId]?.queueReview = nil
    transcripts[sessionId] = entries.map { entry in
      var delivered = entry
      if delivered.kind == .queued {
        delivered.kind = nil
      }
      return delivered
    }
    await emit(.writeResult(requestId: requestId, error: nil))
    if subscribed.contains(sessionId) {
      let entries = (transcripts[sessionId] ?? []).map { DemoFiles.withSizes($0, uploads: uploads) }
      await emit(.transcript(sessionId: sessionId, entries: entries, replace: true))
    }
    await update(sessionId) { $0.preview = "Thinking…" }
    await later {
      await self.append(sessionId, .assistant, "Breaking changes now come first in the notes.")
      await self.update(sessionId) {
        $0.state = .done
        $0.preview = "Done. Replied to your message."
      }
    }
  }
}
