import Foundation

/// Branch naming, remote URL sanitization, diff header path parsing, and prompt note formatting for handoff.
public extension SessionHandoffSafety {
  /// Generates a safe isolated branch name (`handoff/<slug>-<yyyyMMdd-HHmmss>`).
  static func worktreeBranchName(
    sourceBranch: String,
    at date: Date,
    suffix: String = ""
  ) -> String {
    let rawSlug = slug(from: sourceBranch)
    let stamp = utcTimestamp(date)
    let cleanSuffix = slug(from: suffix)
    let tail = cleanSuffix.isEmpty ? stamp : "\(stamp)-\(cleanSuffix.prefix(8))"
    let maxSlugLength = max(
      8,
      SessionHandoffLimits.maxBranchBytes - SessionHandoffLimits.defaultBranchPrefix.count - tail.count - 1
    )
    let trimmedSlug = String(rawSlug.prefix(maxSlugLength)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    let safeSlug = trimmedSlug.isEmpty ? "session" : trimmedSlug
    return "\(SessionHandoffLimits.defaultBranchPrefix)\(safeSlug)-\(tail)"
  }

  /// Strips credentials/userinfo from a git remote URL and caps length.
  static func sanitizedRemoteURL(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !hasControlCharacters(trimmed) else { return nil }
    if var components = URLComponents(string: trimmed), components.scheme != nil {
      components.user = nil
      components.password = nil
      if let cleaned = components.string {
        return String(cleaned.prefix(SessionHandoffLimits.maxRemoteURLCharacters))
      }
    }
    return String(trimmed.prefix(SessionHandoffLimits.maxRemoteURLCharacters))
  }

  /// Canonical remote comparison key (normalizes SSH/HTTPS GitHub-style URLs and `.git` suffix).
  static func normalizedRemoteKey(_ raw: String?) -> String? {
    guard let cleaned = sanitizedRemoteURL(raw) else { return nil }
    var value = cleaned.lowercased()
    if value.hasSuffix(".git") {
      value = String(value.dropLast(4))
    }
    if value.hasSuffix("/") {
      value = String(value.dropLast())
    }
    if let range = value.range(of: "://") {
      value = String(value[range.upperBound...])
    } else if let atIndex = value.firstIndex(of: "@") {
      value = String(value[value.index(after: atIndex)...])
      value = value.replacingOccurrences(of: ":", with: "/", range: value.startIndex ..< value.endIndex)
    }
    return value.isEmpty ? nil : value
  }

  /// Strips ANSI escapes and control characters from a user note and enforces length cap.
  static func sanitizeNote(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let stripped = stripControlAndANSI(raw, allowNewlines: true).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !stripped.isEmpty else { return nil }
    return String(stripped.prefix(SessionHandoffLimits.maxNoteCharacters))
  }

  /// Builds a clear, bounded prompt note for continuing work in the newly created destination worktree.
  static func buildReadyPromptNote(
    summary: HandoffSummary,
    destinationBranch: String,
    worktreePath: String,
    note: String?
  ) -> String {
    let safeRepo = String(
      stripControlAndANSI(summary.repoName, allowNewlines: false)
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .prefix(SessionHandoffLimits.maxRepoNameCharacters)
    )
    let safeBranch = String(
      stripControlAndANSI(summary.sourceBranch, allowNewlines: false)
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .prefix(SessionHandoffLimits.maxBranchBytes)
    )
    var lines = [
      "Continued from cross-host session handoff.",
      "Repository: \(safeRepo.isEmpty ? "repository" : safeRepo)",
      "Source branch: \(safeBranch.isEmpty ? "unknown" : safeBranch) (\(String(summary.headCommit.prefix(12))))",
      "Isolated branch: \(destinationBranch)",
      "Worktree: \(worktreePath)",
      "Transferred: \(summary.unpushedCommitCount) commit(s), \(summary.uncommittedFileCount) modified file(s), "
        + "\(summary.untrackedFileCount) untracked file(s).",
    ]
    if let cleanNote = sanitizeNote(note) {
      lines.append("")
      lines.append("Handoff note:")
      lines.append(cleanNote)
    }
    return lines.joined(separator: "\n")
  }

  /// Extracts all file paths referenced by a git diff header line, rejecting C-escaped quoted paths.
  static func patchHeaderPaths(_ line: String) throws(SessionHandoffValidationError) -> [String] {
    if line.hasPrefix("diff --git ") {
      return try parseDiffGitHeaderPaths(String(line.dropFirst("diff --git ".count)))
    }
    if line.hasPrefix("--- ") || line.hasPrefix("+++ ") {
      let raw = String(line.dropFirst(4)).split(separator: "\t", maxSplits: 1).first.map(String.init) ?? ""
      if raw == "/dev/null" {
        return []
      }
      return try [stripDiffPrefix(safeUnquoteDiffPath(raw))]
    }
    for prefix in ["rename from ", "rename to ", "copy from ", "copy to "] where line.hasPrefix(prefix) {
      let raw = String(line.dropFirst(prefix.count))
      return try [safeUnquoteDiffPath(raw)]
    }
    return []
  }

  private static func parseDiffGitHeaderPaths(_ remainder: String) throws(SessionHandoffValidationError) -> [String] {
    if remainder.contains("\"") {
      return try parseQuotedDiffGitPair(remainder)
    }
    if let splitRange = remainder.range(of: " b/") {
      let first = String(remainder[..<splitRange.lowerBound])
      let second = String(remainder[remainder.index(after: splitRange.lowerBound)...])
      return [stripDiffPrefix(first), stripDiffPrefix(second)]
    }
    let tokens = remainder.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
    guard tokens.count == 2 else {
      throw .unsafePath(remainder)
    }
    return [stripDiffPrefix(String(tokens[0])), stripDiffPrefix(String(tokens[1]))]
  }

  private static func parseQuotedDiffGitPair(_ remainder: String) throws(SessionHandoffValidationError) -> [String] {
    var paths: [String] = []
    var index = remainder.startIndex
    while index < remainder.endIndex {
      while index < remainder.endIndex, remainder[index] == " " {
        index = remainder.index(after: index)
      }
      guard index < remainder.endIndex else { break }
      if remainder[index] == "\"" {
        let start = index
        index = remainder.index(after: index)
        while index < remainder.endIndex, remainder[index] != "\"" {
          if remainder[index] == "\\" {
            throw .unsafePath(remainder)
          }
          index = remainder.index(after: index)
        }
        guard index < remainder.endIndex else { throw .unsafePath(remainder) }
        index = remainder.index(after: index)
        try paths.append(stripDiffPrefix(safeUnquoteDiffPath(String(remainder[start ..< index]))))
      } else {
        let start = index
        while index < remainder.endIndex, remainder[index] != " " {
          index = remainder.index(after: index)
        }
        paths.append(stripDiffPrefix(String(remainder[start ..< index])))
      }
    }
    guard paths.count == 2 else { throw .unsafePath(remainder) }
    return paths
  }

  private static func stripDiffPrefix(_ path: String) -> String {
    if path.hasPrefix("a/") || path.hasPrefix("b/") {
      return String(path.dropFirst(2))
    }
    return path
  }

  private static func safeUnquoteDiffPath(_ raw: String) throws(SessionHandoffValidationError) -> String {
    guard raw.hasPrefix("\"") || raw.hasSuffix("\"") else { return raw }
    guard raw.hasPrefix("\""), raw.hasSuffix("\""), raw.count >= 2 else {
      throw .unsafePath(raw)
    }
    let inner = String(raw.dropFirst().dropLast())
    guard !inner.contains("\\") else {
      throw .unsafePath(raw)
    }
    return inner
  }

  private static func slug(from raw: String) -> String {
    var result = ""
    var previousDash = false
    for scalar in raw.lowercased().unicodeScalars {
      if (scalar.value >= 0x61 && scalar.value <= 0x7A) || (scalar.value >= 0x30 && scalar.value <= 0x39) {
        result.unicodeScalars.append(scalar)
        previousDash = false
      } else if !previousDash, !result.isEmpty {
        result.append("-")
        previousDash = true
      }
    }
    return result.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
  }

  private static func utcTimestamp(_ date: Date) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
    let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    let y = pad(c.year ?? 1970, width: 4)
    let mo = pad(c.month ?? 1, width: 2)
    let d = pad(c.day ?? 1, width: 2)
    let h = pad(c.hour ?? 0, width: 2)
    let mi = pad(c.minute ?? 0, width: 2)
    let s = pad(c.second ?? 0, width: 2)
    return "\(y)\(mo)\(d)-\(h)\(mi)\(s)"
  }

  private static func pad(_ value: Int, width: Int) -> String {
    let text = String(max(0, value))
    return text.count >= width ? text : String(repeating: "0", count: width - text.count) + text
  }

  private static func stripControlAndANSI(_ text: String, allowNewlines: Bool) -> String {
    var output = ""
    output.reserveCapacity(text.count)
    var index = text.startIndex
    while index < text.endIndex {
      let char = text[index]
      if char == "\u{1B}" {
        index = skipANSISequence(in: text, from: index)
        continue
      }
      let allowedWhitespace = allowNewlines && (char == "\n" || char == "\t")
      if allowedWhitespace || !char.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
        output.append(char)
      }
      index = text.index(after: index)
    }
    return output
  }

  private static func skipANSISequence(in text: String, from start: String.Index) -> String.Index {
    var index = text.index(after: start)
    guard index < text.endIndex, text[index] == "[" else { return index }
    index = text.index(after: index)
    while index < text.endIndex {
      let scalar = text[index].unicodeScalars.first?.value ?? 0
      index = text.index(after: index)
      if scalar >= 0x40, scalar <= 0x7E {
        break
      }
    }
    return index
  }
}
