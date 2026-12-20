import Foundation

/// Unified diff patch validation for cross-host session handoff: rejects binary patches,
/// non-regular file modes (all octal symlink/gitlink variants), C-escaped paths, and unsafe paths.
public extension SessionHandoffSafety {
  private static let allowedRegularFileModes: Set<UInt32> = [0o100644, 0o100755]

  static func validateUnifiedPatch(_ data: Data) throws(SessionHandoffValidationError) {
    if looksBinary(data) {
      throw .binaryContentNotSupported("unified patch")
    }
    guard let text = String(bytes: data, encoding: .utf8) else {
      throw .binaryContentNotSupported("unified patch")
    }
    var tracker = HunkTracker()
    for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = String(rawLine)
      if line.hasPrefix("diff --git ") {
        tracker.reset()
        try validatePatchHeaderLine(line)
        continue
      }
      if tracker.consumeIfInsideHunk(line) {
        continue
      }
      if tracker.startHunkIfHeader(line) {
        continue
      }
      try validatePatchHeaderLine(line)
    }
  }

  private static func validatePatchHeaderLine(_ line: String) throws(SessionHandoffValidationError) {
    if line == "GIT binary patch" || line.hasPrefix("Binary files ") {
      throw .binaryContentNotSupported("unified patch")
    }
    if let modeToken = patchModeToken(line) {
      guard let mode = parseStrictOctalMode(modeToken), allowedRegularFileModes.contains(mode) else {
        throw .unsafePath("file mode \(modeToken)")
      }
    }
    for path in try patchHeaderPaths(line) {
      guard isSafeRelativePath(path) else {
        throw .unsafePath(path)
      }
    }
  }

  private static func patchModeToken(_ line: String) -> String? {
    let prefixes = ["new file mode ", "deleted file mode ", "old mode ", "new mode "]
    for prefix in prefixes where line.hasPrefix(prefix) {
      return String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
    }
    if line.hasPrefix("index ") {
      let tokens = line.split(separator: " ", omittingEmptySubsequences: true)
      if tokens.count >= 3 {
        return String(tokens[2])
      }
    }
    return nil
  }

  private static func parseStrictOctalMode(_ token: String) -> UInt32? {
    guard !token.isEmpty, token.count <= 8,
          token.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x37 })
    else { return nil }
    return UInt32(token, radix: 8)
  }
}

/// Tracks remaining old/new line counts inside a unified diff hunk so file headers are never missed
/// while deleted content lines starting with `-- ` inside a hunk are not misread as headers.
private struct HunkTracker {
  private var oldRemaining = 0
  private var newRemaining = 0

  var isInsideHunk: Bool {
    oldRemaining > 0 || newRemaining > 0
  }

  mutating func reset() {
    oldRemaining = 0
    newRemaining = 0
  }

  mutating func startHunkIfHeader(_ line: String) -> Bool {
    guard line.hasPrefix("@@ -"), let closing = line.range(
      of: " @@",
      range: line.index(line.startIndex, offsetBy: 3) ..< line.endIndex
    ) else {
      return false
    }
    let header = line[line.index(line.startIndex, offsetBy: 3) ..< closing.lowerBound]
    let parts = header.split(separator: " ", omittingEmptySubsequences: true)
    guard parts.count == 2, parts[0].hasPrefix("-"), parts[1].hasPrefix("+"),
          let oldCount = Self.parseCount(parts[0].dropFirst()),
          let newCount = Self.parseCount(parts[1].dropFirst())
    else { return false }
    oldRemaining = oldCount
    newRemaining = newCount
    return true
  }

  mutating func consumeIfInsideHunk(_ line: String) -> Bool {
    guard isInsideHunk else { return false }
    guard let first = line.first else {
      oldRemaining = max(0, oldRemaining - 1)
      newRemaining = max(0, newRemaining - 1)
      return true
    }
    switch first {
    case " ":
      oldRemaining = max(0, oldRemaining - 1)
      newRemaining = max(0, newRemaining - 1)
      return true
    case "-":
      guard oldRemaining > 0 else {
        reset()
        return false
      }
      oldRemaining -= 1
      return true
    case "+":
      guard newRemaining > 0 else {
        reset()
        return false
      }
      newRemaining -= 1
      return true
    case "\\":
      return true
    default:
      reset()
      return false
    }
  }

  private static func parseCount(_ spec: Substring) -> Int? {
    let pieces = spec.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
    guard !pieces.isEmpty, Int(pieces[0]) != nil else { return nil }
    if pieces.count == 1 {
      return 1
    }
    guard let count = Int(pieces[1]), count >= 0 else { return nil }
    return count
  }
}
