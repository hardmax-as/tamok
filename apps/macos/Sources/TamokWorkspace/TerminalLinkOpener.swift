import AppKit
import Foundation
import SwiftTerm

/// Strict validator and extractor for untrusted terminal links (OSC 8 hyperlinks and implicit URLs).
/// Terminal output is untrusted input: only validated `https`, `http`, and `mailto` URLs ever leave the view,
/// and only on an explicit user click or context-menu action.
nonisolated enum TerminalLinkOpener {
  static let maxLength = 4096
  static let allowedWebSchemes: Set<String> = ["https", "http", "mailto"]

  private static let trailingTrimScalars = CharacterSet(charactersIn: ".,;:!?\"'<>")
  private static let urlTokenRegex = try? NSRegularExpression(
    pattern: #"(?:https?://|mailto:)[^\s<>\"'`]+"#,
    options: [.caseInsensitive]
  )

  /// Validates an untrusted link string and returns a safe `http`, `https`, or `mailto` URL, or `nil`.
  static func sanitizedWebURL(from raw: String) -> URL? {
    guard !raw.isEmpty, raw.utf8.count <= maxLength else { return nil }
    let containsUnsafeScalar = raw.unicodeScalars.contains { scalar in
      CharacterSet.controlCharacters.contains(scalar)
        || CharacterSet.newlines.contains(scalar)
        || CharacterSet.whitespaces.contains(scalar)
        || scalar.properties.generalCategory == .format
    }
    guard !containsUnsafeScalar,
          let components = URLComponents(string: raw),
          let scheme = components.scheme?.lowercased(),
          allowedWebSchemes.contains(scheme)
    else { return nil }

    switch scheme {
    case "http", "https":
      guard let host = components.host, !host.isEmpty else { return nil }
    case "mailto":
      guard !components.path.isEmpty else { return nil }
    default:
      return nil
    }
    return components.url
  }

  /// Opens a user-activated terminal link request when its target passes strict web-scheme validation.
  @MainActor
  @discardableResult
  static func open(_ request: TerminalLinkRequest, openURL: (URL) -> Void) -> Bool {
    guard let url = sanitizedWebURL(from: request.link) else { return false }
    openURL(url)
    return true
  }

  /// Finds a valid `http`, `https`, or `mailto` URL covering `(row, column)` in a viewport snapshot,
  /// joining soft-wrapped continuation lines so long URLs remain clickable across line wraps.
  static func urlAt(column: Int, row: Int, in rows: [TerminalContentRowSnapshot]) -> URL? {
    guard row >= 0, row < rows.count, column >= 0 else { return nil }
    let (logicalLine, targetOffset) = logicalLineAndOffset(forRow: row, column: column, in: rows)
    guard !logicalLine.isEmpty, targetOffset >= 0 else { return nil }
    return urlInLogicalLine(logicalLine, atUTF16Offset: targetOffset)
  }

  private static func logicalLineAndOffset(
    forRow row: Int,
    column: Int,
    in rows: [TerminalContentRowSnapshot]
  ) -> (String, Int) {
    var startRow = row
    while startRow > 0, rows[startRow].isWrapped {
      startRow -= 1
    }
    var endRow = row
    while endRow + 1 < rows.count, rows[endRow + 1].isWrapped {
      endRow += 1
    }

    var combined = ""
    var targetOffset = -1
    for current in startRow ... endRow {
      let cells = rows[current].cells
      let rowStartUTF16 = combined.utf16.count
      var rowText = ""
      var offsetInRow: Int?
      for (index, cell) in cells.enumerated() {
        if current == row, index == column {
          offsetInRow = rowText.utf16.count
        }
        if !cell.isBlank {
          rowText.append(cell.text)
        } else if cell.width > 0 {
          rowText.append(" ")
        }
      }
      if current == row {
        targetOffset = rowStartUTF16 + (offsetInRow ?? rowText.utf16.count)
      }
      if current == endRow {
        while rowText.last == " " {
          rowText.removeLast()
        }
      }
      combined.append(rowText)
    }
    return (combined, targetOffset)
  }

  private static func urlInLogicalLine(_ line: String, atUTF16Offset offset: Int) -> URL? {
    guard let regex = urlTokenRegex else { return nil }
    let nsLine = line as NSString
    let matches = regex.matches(in: line, range: NSRange(location: 0, length: nsLine.length))
    for match in matches {
      let rawRange = match.range
      guard offset >= rawRange.location, offset < rawRange.location + rawRange.length else { continue }
      let rawToken = nsLine.substring(with: rawRange)
      let trimmed = trimBalancedDelimiters(rawToken)
      let trimmedEnd = rawRange.location + trimmed.utf16.count
      guard offset < trimmedEnd else { continue }
      if let url = sanitizedWebURL(from: trimmed) {
        return url
      }
    }
    return nil
  }

  private static func trimBalancedDelimiters(_ token: String) -> String {
    var text = token
    while let last = text.unicodeScalars.last {
      if trailingTrimScalars.contains(last) {
        text.removeLast()
        continue
      }
      let matchingOpen: Character? = switch last {
      case ")": "("
      case "]": "["
      case "}": "{"
      default: nil
      }
      if let open = matchingOpen {
        let close = Character(last)
        let opens = text.count { $0 == open }
        let closes = text.count { $0 == close }
        if closes > opens {
          text.removeLast()
          continue
        }
      }
      break
    }
    return text
  }
}
