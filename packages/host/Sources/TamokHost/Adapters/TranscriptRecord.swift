#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation

/// A fallback cursor identifies this occurrence of the record, even in a wider tail or after an append.
struct TranscriptRecord {
  let object: [String: Any]
  let offset: UInt64
  let bytes: Data

  var fallbackID: String {
    let digest = Data(SHA256.hash(data: bytes)).base64EncodedString()
    return "jsonl-\(offset)-\(digest)"
  }

  static func records(_ data: Data, startingAt start: UInt64) -> [Self] {
    data.split(separator: 10).compactMap { line in
      guard line.count <= 2 * 1024 * 1024, let object = JSONLines.object(line) else { return nil }
      return Self(object: object, offset: start + UInt64(line.startIndex - data.startIndex), bytes: line)
    }
  }
}
