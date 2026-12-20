import Foundation
import TamokProtocol

/// The reply each Claude Code session is writing, put together from its `MessageDisplay` hook batches
/// (TAM-44), by Claude's session id. Kept in memory only, capped, and forgotten after `lifetime`.
struct StreamingReplyStore {
  static let lifetime: TimeInterval = 10 * 60
  static let maxSessions = 64

  struct Reply: Equatable {
    var messageID: String
    var text: String
    var nextIndex: Int
    var complete: Bool
    var truncated: Bool
    var updatedAt: Date
  }

  private var replies: [String: Reply] = [:]

  var count: Int {
    replies.count
  }

  /// A batch of a new message starts the text over; a batch that is not the next one expected (the host
  /// started, or missed one) marks it truncated.
  mutating func add(_ batch: MessageDisplayBatch, agentSessionID: String, at time: Date) {
    var reply = replies[agentSessionID] ?? Reply(
      messageID: batch.messageID, text: "", nextIndex: 0, complete: false, truncated: false, updatedAt: time
    )
    if reply.messageID != batch.messageID {
      reply = Reply(
        messageID: batch.messageID,
        text: "",
        nextIndex: 0,
        complete: false,
        truncated: false,
        updatedAt: time
      )
    }
    if batch.index != reply.nextIndex {
      reply.truncated = true
    }
    reply.text += batch.delta
    if reply.text.count > StreamingText.maxCharacters {
      reply.text = String(reply.text.suffix(StreamingText.maxCharacters))
      reply.truncated = true
    }
    reply.nextIndex = batch.index + 1
    reply.complete = batch.final
    reply.updatedAt = time
    replies[agentSessionID] = reply
    if replies.count > Self.maxSessions, let oldest = replies.min(by: { $0.value.updatedAt < $1.value.updatedAt }) {
      replies.removeValue(forKey: oldest.key)
    }
  }

  mutating func clear(agentSessionID: String) {
    replies.removeValue(forKey: agentSessionID)
  }

  /// The reply with its trailing newline trimmed; nil when there is none or it is older than `lifetime`.
  func reply(agentSessionID: String, now: Date) -> Reply? {
    guard var reply = replies[agentSessionID], now.timeIntervalSince(reply.updatedAt) <= Self.lifetime else {
      return nil
    }
    while reply.text.last?.isNewline == true {
      reply.text.removeLast()
    }
    return reply
  }
}
