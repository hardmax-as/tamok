#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation

/// The dialog last parsed from each session's screen. `ScreenDialog.parse` depends only on the text,
/// so a screen whose digest matches the previous pass reuses that result instead of parsing again.
struct ScreenParseCache {
  private struct Entry {
    var digest: SHA256Digest
    var dialog: ScreenDialog?
  }

  private var previous: [String: Entry] = [:]
  private var current: [String: Entry] = [:]

  /// The dialog on `screen` for the session `name` in this pass.
  mutating func dialog(
    for name: String, screen: String, parse: (String) -> ScreenDialog? = ScreenDialog.parse
  ) -> ScreenDialog? {
    let digest = SHA256.hash(data: Data(screen.utf8))
    if let entry = current[name] ?? previous[name], entry.digest == digest {
      current[name] = entry
      return entry.dialog
    }
    let entry = Entry(digest: digest, dialog: parse(screen))
    current[name] = entry
    return entry.dialog
  }

  /// Forgets sessions this pass did not read, such as ones that ended.
  mutating func endPass() {
    previous = current
    current = [:]
  }
}
