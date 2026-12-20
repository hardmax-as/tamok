import Foundation

/// Sanitization and length cap for user-chosen session titles (`ClientFrame.renameSession`).
public nonisolated enum SessionRename {
  public static let maxTitleCharacters = 120

  /// Normalizes a user-supplied title to a single clean line up to `maxTitleCharacters`.
  /// Returns `nil` when `raw` is nil or contains only whitespace/control characters (resets to the default title).
  public static func sanitize(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let cleaned = raw.unicodeScalars.map { scalar -> Character in
      if CharacterSet.newlines.contains(scalar) || scalar == "\t" {
        return " "
      }
      if scalar.value < 0x20 || (0x7F ... 0x9F).contains(scalar.value) {
        return " "
      }
      return Character(scalar)
    }
    let collapsed = String(cleaned)
      .split(whereSeparator: \.isWhitespace)
      .joined(separator: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !collapsed.isEmpty else { return nil }
    return String(collapsed.prefix(maxTitleCharacters))
  }
}
