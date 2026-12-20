import Foundation
import TamokProtocol

/// Transcript frames that always fit (TAM-179). Every frame is measured with the wire encoder, so no frame the
/// host sends is larger than `WireLimits.maxFrameBytes`, which the app drops unread. An entry too large for a
/// frame on its own is trimmed by bytes (the longer of its text and tool output first), not sent oversized.
extension SubscriptionStreams {
  /// The most one batch of frames may carry: a replace keeps the newest entries that fit.
  static let maxBatchBytes = 4 * WireLimits.maxFrameBytes

  /// Splits entries into frames that each encode to at most `limit` bytes. The first frame carries `replace`;
  /// later ones append. Entries that cannot fit even after trimming are left out.
  static func transcriptFrames(
    _ sessionId: String, _ entries: [TranscriptEntry], replace: Bool, limit: Int = WireLimits.maxFrameBytes
  ) -> [ServerFrame] {
    // A frame's size is the empty frame plus each entry plus one comma between entries; `replace: false` is
    // the longer flag, so this overhead holds for every frame.
    let budget = limit - TranscriptFrameBudget.encodedSize(ServerFrame.transcript(
      sessionId: sessionId,
      entries: [],
      replace: false
    ))
    var frames: [ServerFrame] = []
    var chunk: [TranscriptEntry] = []
    var size = 0
    for original in entries {
      guard let entry = TranscriptFrameBudget.fitted(original, maxBytes: budget) else { continue }
      let entrySize = TranscriptFrameBudget.encodedSize(entry)
      if !chunk.isEmpty, size + 1 + entrySize > budget {
        frames.append(.transcript(sessionId: sessionId, entries: chunk, replace: replace && frames.isEmpty))
        chunk = []
        size = 0
      }
      size += chunk.isEmpty ? entrySize : entrySize + 1
      chunk.append(entry)
    }
    if !chunk.isEmpty || frames.isEmpty {
      frames.append(.transcript(sessionId: sessionId, entries: chunk, replace: replace && frames.isEmpty))
    }
    return frames
  }

  /// The newest entries whose encoded sizes add up to at most `maxBytes`, in their original order.
  static func newest(_ entries: [TranscriptEntry], within maxBytes: Int) -> [TranscriptEntry] {
    var total = 0
    var kept = 0
    for entry in entries.reversed() {
      total += TranscriptFrameBudget.encodedSize(TranscriptFrameBudget.fitted(
        entry,
        maxBytes: WireLimits.maxFrameBytes
      ) ?? entry) + 1
      guard total <= maxBytes else { break }
      kept += 1
    }
    return Array(entries.suffix(kept))
  }
}
