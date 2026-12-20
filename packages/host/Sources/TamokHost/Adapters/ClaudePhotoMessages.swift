import Foundation
import TamokProtocol

extension ClaudeParsers {
  /// Claude can concatenate separately captioned pastes into a single text block when it drains its queue.
  /// Only real image blocks with the matching paste IDs establish caption boundaries.
  static func photoMessages(
    _ blocks: [[String: Any]], pasteIDs: [Int]?, id: String, timestamp: Date?, kind: TranscriptEntry.Kind? = nil
  ) -> [TranscriptEntry]? {
    let images = blocks.filter { $0["type"] as? String == "image" }
    guard !images.isEmpty, images.count <= WireLimits.maxAttachmentsPerMessage,
          blocks.allSatisfy({ ["text", "image"].contains($0["type"] as? String ?? "") }),
          let textIndex = blocks.firstIndex(where: { $0["type"] as? String == "text" }),
          let text = visibleText(plainText(blocks)) else { return nil }
    let handles = images.map { ($0["source"] as? [String: Any]).flatMap(TranscriptImages.capture) }
    let base = kind == .queued ? id : "\(id):\(textIndex)"
    func entry(_ caption: String, _ indices: Range<Int>) -> TranscriptEntry {
      let rowID = indices.lowerBound == 0 ? base : "\(base):photo-\(indices.lowerBound)"
      var row = TranscriptEntry(id: rowID, role: .user, text: caption, timestamp: timestamp, kind: kind)
      let available = handles[indices].compactMap(\.self)
      row.userImageIDs = available.isEmpty ? nil : available
      return row
    }

    let markers = text.matches(of: /\[Image #(\d+)\]/)
    guard let pasteIDs, markers.count == images.count, pasteIDs.count == images.count,
          Set(pasteIDs).count == images.count,
          markers.compactMap({ Int($0.output.1) }) == pasteIDs,
          markers.first?.range.lowerBound == text.startIndex
    else {
      return [entry(text, images.indices)]
    }
    var rows: [TranscriptEntry] = []
    var start = 0
    for index in markers.indices {
      let next = index + 1
      let end = next < markers.count ? markers[next].range.lowerBound : text.endIndex
      // Adjacent markers are several photos on one caption.
      if next == markers.count || !text[markers[index].range.upperBound ..< end].allSatisfy(\.isWhitespace) {
        rows.append(entry(String(text[markers[start].range.lowerBound ..< end]), start ..< next))
        start = next
      }
    }
    return rows
  }
}
