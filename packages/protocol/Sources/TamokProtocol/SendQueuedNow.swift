#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation

/// Issued by a queue owner for one turn. The ordered digest covers every waiting entry's ID and exact UTF-8 text.
public struct QueueReview: Codable, Equatable, Hashable, Sendable {
  public let turn: UUID
  public let digest: Data

  public init?(turn: UUID, entries: [TranscriptEntry]) {
    let waiting = entries.filter { $0.kind == .queued }
    guard !waiting.isEmpty else { return nil }
    var hash = SHA256()
    for entry in waiting {
      guard entry.role == .user else { return nil }
      for field in [entry.id, entry.text] {
        var length = UInt64(field.utf8.count).bigEndian
        withUnsafeBytes(of: &length) { hash.update(bufferPointer: $0) }
        hash.update(data: Data(field.utf8))
      }
    }
    self.turn = turn
    digest = Data(hash.finalize())
  }
}

public extension SessionCapabilities {
  /// The source owns this queue and supports consuming the reviewed turn and entries as one operation.
  static let sendQueuedNow = SessionCapabilities(rawValue: 1 << 19)
}
