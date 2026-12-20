import Foundation

/// The byte budget for an encoded transcript entry, including escaped text and tool output.
public enum TranscriptFrameBudget {
  /// The entry itself when it encodes to at most `maxBytes`; else a copy with its text and tool output trimmed
  /// by bytes, then without file details; nil when even that does not fit.
  public static func fitted(_ entry: TranscriptEntry, maxBytes: Int) -> TranscriptEntry? {
    var entry = entry
    var size = encodedSize(entry)
    // Each pass drops at least the excess in UTF-8 bytes, and JSON escapes only make a byte longer, so two
    // passes normally suffice; the bound keeps a pathological entry from looping.
    for _ in 0 ..< 8 where size > maxBytes {
      let excess = size - maxBytes
      let output = entry.toolResult?.output ?? ""
      if entry.text.utf8.count >= output.utf8.count, !entry.text.isEmpty {
        entry.text = trimmed(entry.text, dropping: excess)
      } else if !output.isEmpty {
        entry.toolResult?.output = trimmed(output, dropping: excess)
      } else {
        break
      }
      size = encodedSize(entry)
    }
    if size > maxBytes {
      entry.toolFilePaths = nil
      entry.fileSizes = nil
      entry.fileRefusals = nil
      size = encodedSize(entry)
    }
    return size <= maxBytes ? entry : nil
  }

  /// `text` without its last `excess` UTF-8 bytes (and room for the ellipsis), cut between Unicode scalars.
  public static func trimmed(_ text: String, dropping excess: Int) -> String {
    let ellipsis = "…"
    let target = max(0, text.utf8.count - excess - ellipsis.utf8.count)
    var bytes = 0
    var scalars = String.UnicodeScalarView()
    for scalar in text.unicodeScalars {
      bytes += String(scalar).utf8.count
      guard bytes <= target else { break }
      scalars.append(scalar)
    }
    return String(scalars) + ellipsis
  }

  public static func encodedSize(_ value: some Encodable) -> Int {
    (try? WireCoding.wireEncoder().encode(value).count) ?? .max
  }
}
