import Foundation
import TamokProtocol

/// `ClientFrame.readSubagent` (TAM-47): one subagent's transcript, then exactly one `writeResult`. A read, so
/// it passes no write gate and is not audited.
extension ClientConnection {
  func readSubagent(requestId: String, sessionId: String, subagentId: String) async {
    let requestId = String(requestId.prefix(128))
    do {
      let entries = try await server.registry.subagentTranscript(
        sessionID: sessionId,
        subagentID: String(subagentId.prefix(WireLimits.maxSubagentIDCharacters)),
        limit: Self.transcriptLimit
      )
      outbox.yield(Self.subagentFrame(sessionId: sessionId, subagentId: subagentId, entries: entries))
      outbox.yield(.writeResult(requestId: requestId, error: nil))
    } catch {
      outbox.yield(.writeResult(requestId: requestId, error: Self.wireError(error)))
    }
  }

  /// One frame under `WireLimits.maxFrameBytes`: texts capped, then the oldest entries dropped until it fits.
  static func subagentFrame(sessionId: String, subagentId: String, entries: [TranscriptEntry]) -> ServerFrame {
    var kept = entries.suffix(transcriptLimit).map(SubscriptionStreams.capped)
    let budget = WireLimits.maxFrameBytes - 1024
    func frame() -> ServerFrame {
      .subagentTranscript(SubagentTranscript(sessionId: sessionId, subagentId: subagentId, entries: kept))
    }
    while !kept.isEmpty, (encode(frame())?.utf8.count ?? .max) > budget {
      kept.removeFirst(max(1, kept.count / 8))
    }
    return frame()
  }
}
