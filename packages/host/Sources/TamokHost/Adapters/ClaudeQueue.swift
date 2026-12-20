#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation
import TamokProtocol

/// Messages waiting in Claude Code's own queue (TAM-184). A message typed while Claude works is queued by Claude Code,
/// which records `queue-operation` rows: `enqueue` with the text, then `dequeue` when the turn ends and the message
/// becomes the next user message, or `remove` when it leaves the queue otherwise (`absorbed_mid_turn`: handed to the
/// model at a tool result and written as a `queued_command` attachment). Until then the message is a `.queued` entry
/// at the place it was sent, which the app offers to Send now. Verified with Claude Code 2.1.337
/// (docs/versions/2026-12-05-send-queued-now.md).
struct ClaudeQueue {
  static let idPrefix = "queue:"

  private var waiting: [(id: String, content: Data)] = []
  private var seen: [String: Int] = [:]
  private(set) var gone: Set<String> = []

  /// A tail can omit the enqueue for an unlabelled dequeue.
  private(set) var hasUnknownPrefix: Bool

  init(includesStart: Bool = true) {
    hasUnknownPrefix = !includesStart
  }

  /// The entry for an `enqueue` row; nil for every other row, which only ends waiting.
  mutating func apply(_ line: [String: Any]) -> TranscriptEntry? {
    switch line["operation"] as? String {
    case "enqueue":
      guard let raw = ClaudeParsers.plainText(line["content"]), let text = ClaudeParsers.visibleText(raw) else {
        hasUnknownPrefix = true
        return nil
      }
      let content = Data(SHA256.hash(data: Data(raw.utf8)))
      let rawStamp = line["timestamp"] as? String ?? ""
      let date = rawStamp.utf8.count <= 64 ? ISODate.parse(rawStamp) : nil
      let stamp = date != nil ? rawStamp : content.base64EncodedString()
      let count = seen[stamp, default: 0]
      seen[stamp] = count + 1
      let id = Self.idPrefix + stamp + (count == 0 ? "" : "-\(count)")
      waiting.append((id, content))
      return TranscriptEntry(id: id, role: .user, text: text, timestamp: date, kind: .queued)
    case "dequeue":
      if !hasUnknownPrefix, !waiting.isEmpty {
        gone.insert(waiting.removeFirst().id)
      }
    case "remove":
      guard let raw = ClaudeParsers.plainText(line["content"]) else {
        hasUnknownPrefix = true
        return nil
      }
      let content = Data(SHA256.hash(data: Data(raw.utf8)))
      if let index = waiting.firstIndex(where: { $0.content == content }) {
        gone.insert(waiting.remove(at: index).id)
      } else {
        hasUnknownPrefix = true
      }
    default:
      // An operation this version does not know: nothing is shown as waiting rather than something that is not.
      hasUnknownPrefix = true
      gone.formUnion(waiting.map(\.id))
      waiting.removeAll()
    }
    return nil
  }

  /// Only entries still waiting keep `.queued`. A `queued_command` attachment is a message Claude has already read,
  /// so it is shown as an ordinary user message.
  static func settled(_ entries: [TranscriptEntry]) -> [TranscriptEntry] {
    entries.map { entry in
      guard entry.kind == .queued, !entry.id.hasPrefix(idPrefix) else { return entry }
      var read = entry
      read.kind = nil
      return read
    }
  }
}
