import Foundation
import TamokProtocol

extension ScreenDialog {
  /// Closed, recognized layouts only. Keep the original rows, including indentation and wrapping.
  static func completeEvidence(_ screen: String, options: [String]) -> String? {
    guard screen.utf8.count <= maxScreenCharacters, Set(options).count == options.count,
          !screen.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && $0 != "\n" })
    else { return nil }
    let lines = screen.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    guard let end = lines.lastIndex(where: { !$0.isEmpty }) else { return nil }
    let visible = lines[...end]
    guard let last = visible.last?.trimmingCharacters(in: .whitespaces) else { return nil }
    let dialog: [String]
    if last == "Press enter to confirm or esc to cancel",
       let start = uniqueStart(in: visible, matching: {
         $0 == "Would you like to run the following command?"
       })
    {
      dialog = Array(visible[start...])
      guard dialog.dropFirst().first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })?
        .trimmingCharacters(in: .whitespaces).hasPrefix("$ ") == true else { return nil }
    } else if border(last, left: "╰", right: "╯"),
              let start = uniqueStart(in: visible, matching: { border(
                $0,
                left: "╭",
                right: "╮"
              ) })
    {
      dialog = Array(visible[start...])
      let middle = dialog.dropFirst().dropLast().map { $0.trimmingCharacters(in: .whitespaces) }
      guard middle.allSatisfy({ $0.hasPrefix("│") && $0.hasSuffix("│") }),
            middle.first.map({ $0.dropFirst().dropLast().trimmingCharacters(in: .whitespaces) }) == "Bash command",
            middle.contains(where: { $0.contains("Do you want to proceed?") }) else { return nil }
      let body = middle.dropFirst().prefix(while: { !$0.contains("Do you want to proceed?") })
      guard body.contains(where: { !$0.dropFirst().dropLast().trimmingCharacters(in: .whitespaces).isEmpty })
      else { return nil }
    } else if let modern = modernClaudeDialog(in: visible) {
      dialog = modern
    } else {
      return nil
    }
    let detail = dialog.joined(separator: "\n")
    guard
      !detail.contains("…"),
      !hasCollapsedOutputHint(detail),
      options.allSatisfy({ $0.count < maxLabelCharacters && detail.contains($0) })
    else { return nil }
    return detail
  }

  private static func modernClaudeDialog(in visible: ArraySlice<String>) -> [String]? {
    // Strip trailing footer hints and bottom titled borders so tab titles or `ctrl+x` chrome stay out of the evidence.
    var contentEnd = visible.endIndex - 1
    while contentEnd >= visible.startIndex {
      let trimmed = visible[contentEnd].trimmingCharacters(in: .whitespaces)
      if trimmed.isEmpty || isBorder(trimmed) || isTitledBorder(trimmed) || isFooter(trimmed) {
        contentEnd -= 1
      } else {
        break
      }
    }
    guard contentEnd > visible.startIndex else { return nil }
    let trimmedSlice = visible[...contentEnd]
    let starts = trimmedSlice.indices.filter { index in
      guard isHorizontalRule(trimmedSlice[index]),
            let headerIdx = nextNonEmptyIndex(in: trimmedSlice, after: index) else { return false }
      return isModernClaudeHeader(trimmedSlice[headerIdx])
    }
    guard starts.count == 1, let start = starts.first,
          let headerIdx = nextNonEmptyIndex(in: trimmedSlice, after: start)
    else { return nil }
    var dialog = Array(trimmedSlice[headerIdx ... contentEnd])
    dialog[0] = stripPromptHeaderChrome(dialog[0])
    guard let questionIdx = dialog.firstIndex(where: { isModernPromptQuestion($0) }) else { return nil }
    let body = dialog.dropFirst().prefix(questionIdx - 1)
    guard body.contains(where: {
      let t = $0.trimmingCharacters(in: .whitespaces)
      return !t.isEmpty && !isHorizontalRule(t)
    }) else { return nil }
    return dialog
  }

  private static func nextNonEmptyIndex(in lines: ArraySlice<String>, after index: Int) -> Int? {
    var cursor = index + 1
    while cursor < lines.endIndex {
      if !lines[cursor].trimmingCharacters(in: .whitespaces).isEmpty {
        return cursor
      }
      cursor += 1
    }
    return nil
  }

  private static func isHorizontalRule(_ text: String) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespaces)
    return trimmed.count >= 12 && trimmed.allSatisfy { "─━═".contains($0) }
  }

  private static func stripPromptHeaderChrome(_ line: String) -> String {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    if let range = trimmed.range(of: "ctrl+x", options: .caseInsensitive) {
      let prefix = trimmed[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
      if !prefix.isEmpty {
        return prefix
      }
    }
    return trimmed
  }

  private static func isModernClaudeHeader(_ line: String) -> Bool {
    let header = stripPromptHeaderChrome(line)
    let prefixes = [
      "Bash command", "Edit file", "Write file", "Create file", "Update file", "Delete file",
      "Read file", "NotebookEdit", "WebFetch", "WebSearch", "MCP tool", "Shell command",
      "Tool use",
    ]
    return prefixes.contains { header == $0 || header.hasPrefix($0 + " ·") || header.hasPrefix($0 + " (") }
  }

  private static func isModernPromptQuestion(_ line: String) -> Bool {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    return trimmed == "Do you want to proceed?"
      || trimmed.hasPrefix("Do you want to ")
      || trimmed.hasPrefix("Allow ")
      || trimmed == "Would you like to run the following command?"
  }

  private static func hasCollapsedOutputHint(_ detail: String) -> Bool {
    detail.localizedCaseInsensitiveContains("ctrl+o")
      || detail.localizedCaseInsensitiveContains("ctrl+r")
      || detail.localizedCaseInsensitiveContains("truncated")
      || detail.localizedCaseInsensitiveContains("lines hidden")
  }

  private static func uniqueStart(in lines: ArraySlice<String>, matching: (String) -> Bool) -> Int? {
    let matches = lines.indices.filter { matching(lines[$0].trimmingCharacters(in: .whitespaces)) }
    return matches.count == 1 ? matches.first : nil
  }

  private static func border(_ text: String, left: Character, right: Character) -> Bool {
    text.first == left && text.last == right && text.count > 3 && text.dropFirst().dropLast().allSatisfy { $0 == "─" }
  }
}
