import Foundation
import TamokProtocol

// MARK: - Streaming reply text (TAM-44)

public extension SessionRegistry {
  /// A `MessageDisplay` batch (TAM-44). The hook also records a working signal, which matches it to a session.
  func recordStreaming(_ batch: MessageDisplayBatch, agentSessionID: String, at time: Date) {
    streamingReplies.add(batch, agentSessionID: agentSessionID, at: time)
  }

  func clearStreaming(agentSessionID: String) {
    streamingReplies.clear(agentSessionID: agentSessionID)
  }

  /// The reply the session's agent is writing, from its hooks; nil when there is none.
  func streamingText(sessionID: String) -> StreamingText? {
    guard let key = hookKeys[sessionID], let reply = streamingReplies.reply(agentSessionID: key, now: now()) else {
      return nil
    }
    return StreamingText(
      sessionId: sessionID, text: reply.text, source: .hook, complete: reply.complete, truncated: reply.truncated,
      updatedAt: reply.updatedAt
    )
  }
}
