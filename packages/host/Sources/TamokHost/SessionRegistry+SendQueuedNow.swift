import Foundation
import TamokProtocol

/// Only sources that can atomically compare the reviewed turn, recipient and waiting entries before
/// dispatching may opt in (queue-owning sources, or `ZmxSource` for `agy` via live `tag 22` screen
/// verification on the same socket before writing `Alt+M`).
protocol ReviewedQueueSource: SessionSource {
  func deliver(_ review: QueueReview, sessionID: String, instance: UUID?) async throws
}

extension SessionRegistry {
  func decorateSendQueuedNow(_ next: inout [String: SessionSummary]) {
    for (id, var row) in next {
      if routes[id]?.source is any ReviewedQueueSource, row.queueReview != nil,
         row.state == .working, row.pendingPermission == nil
      {
        row.capabilities.insert(.sendQueuedNow)
      } else {
        row.capabilities.remove(.sendQueuedNow)
        row.queueReview = nil
      }
      next[id] = row
    }
  }

  func deliver(_ review: QueueReview, sessionID: String, instance: UUID?) async throws {
    guard let session = merged[sessionID], session.capabilities.contains(.sendQueuedNow),
          session.queueReview == review, session.terminalInstance == instance,
          let route = routes[sessionID], let source = route.source as? any ReviewedQueueSource
    else { throw Self.queueChanged }
    try await source.deliver(review, sessionID: route.rawID, instance: instance)
    await refresh(sourceID: route.source.id)
  }

  static var queueChanged: WireError {
    WireError(
      code: .refused,
      message: "The queue or session changed. Review the waiting messages again.",
      noSessionInput: true
    )
  }
}

extension FixtureSource: ReviewedQueueSource {
  /// Install an agent-owned queue in this isolated fixture.
  func setQueue(_ entries: [TranscriptEntry], sessionID: String) {
    guard var row = sessions[sessionID] else { return }
    transcripts[sessionID, default: []].removeAll { $0.kind == .queued }
    transcripts[sessionID, default: []].append(contentsOf: entries)
    row.queueReview = QueueReview(turn: UUID(), entries: entries)
    sessions[sessionID] = row
    changeContinuation.yield()
  }

  func deliver(_ review: QueueReview, sessionID: String, instance: UUID?) throws {
    let entries = transcripts[sessionID] ?? []
    guard let row = sessions[sessionID], row.state == .working, row.pendingPermission == nil,
          row.terminalInstance == instance, row.queueReview == review,
          QueueReview(turn: review.turn, entries: entries) == review else { throw SessionRegistry.queueChanged }
    sessions[sessionID]?.queueReview = nil
    transcripts[sessionID] = entries.map { entry in
      var delivered = entry
      if delivered.kind == .queued {
        delivered.kind = nil
      }
      return delivered
    }
    changeContinuation.yield()
  }
}
