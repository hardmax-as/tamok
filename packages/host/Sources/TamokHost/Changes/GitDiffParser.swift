import Foundation
import TamokProtocol

/// A unified diff (`git diff --no-color`) → `DiffLine`s with old and new line numbers (TAM-23). Untrusted
/// input: at most `WireLimits.maxDiffLines` lines, each capped at `WireLimits.maxDiffLineCharacters`.
enum GitDiffParser {
  struct Result: Equatable {
    var lines: [DiffLine]
    var truncated: Bool
    var binary: Bool
  }

  static func parse(_ text: String, maxLines: Int = WireLimits.maxDiffLines) -> Result {
    var state = State()
    var truncated = false
    for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
      guard state.lines.count < maxLines else {
        truncated = true
        break
      }
      let line = raw.hasSuffix("\r") ? raw.dropLast() : raw
      if line.hasPrefix("@@") {
        (state.old, state.new) = hunkStarts(line)
        state.inHunk = true
        state.lines.append(DiffLine(kind: .hunk, text: capped(line)))
      } else if state.inHunk {
        state.hunkLine(line)
      } else {
        state.headerLine(line)
      }
    }
    return Result(lines: state.lines, truncated: truncated, binary: state.binary)
  }

  private struct State {
    var lines: [DiffLine] = []
    var old = 0
    var new = 0
    var inHunk = false
    var binary = false

    mutating func headerLine(_ line: Substring) {
      if line.hasPrefix("Binary files") || line.hasPrefix("GIT binary patch") {
        binary = true
      }
      if !line.isEmpty {
        lines.append(DiffLine(kind: .meta, text: capped(line)))
      }
    }

    mutating func hunkLine(_ line: Substring) {
      switch line.first {
      case "+":
        lines.append(DiffLine(kind: .added, text: capped(line.dropFirst()), newLine: new))
        new += 1
      case "-":
        lines.append(DiffLine(kind: .removed, text: capped(line.dropFirst()), oldLine: old))
        old += 1
      case " ":
        lines.append(DiffLine(kind: .context, text: capped(line.dropFirst()), oldLine: old, newLine: new))
        old += 1
        new += 1
      case "\\":
        lines.append(DiffLine(kind: .meta, text: capped(line)))
      case nil:
        return
      default:
        // The next file's header ends the hunk.
        inHunk = false
        headerLine(line)
      }
    }
  }

  /// "@@ -10,3 +12,4 @@ …" → (10, 12). A missing number counts as 1.
  static func hunkStarts(_ line: Substring) -> (Int, Int) {
    var old = 1
    var new = 1
    for part in line.split(separator: " ").prefix(3) {
      let number = part.dropFirst().split(separator: ",").first.flatMap { Int($0) }
      if part.hasPrefix("-") {
        old = number ?? 1
      } else if part.hasPrefix("+") {
        new = number ?? 1
      }
    }
    return (old, new)
  }

  static func capped(_ text: Substring) -> String {
    WireLimits.truncate(String(text), to: WireLimits.maxDiffLineCharacters)
  }
}
