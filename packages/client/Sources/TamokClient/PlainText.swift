import Foundation

/// A bounded, inert preview of untrusted Markdown for inbox rows.
public nonisolated enum PlainText {
  public static let maxInputBytes = 8192
  public static let maxOutputBytes = 1024

  public static func preview(_ source: String) -> String {
    // Cap bytes before parsing, including pathological single graphemes with many combining marks.
    let bounded = capped(source, bytes: maxInputBytes)
    let terminalFree = VTSanitizer.plainText(bounded)
    let text = String(terminalFree.unicodeScalars.filter { scalar in
      !CharacterSet.controlCharacters.contains(scalar) || CharacterSet.whitespacesAndNewlines.contains(scalar)
    })
    let parsed = try? AttributedString(markdown: text, options: .init(
      allowsExtendedAttributes: false, interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible
    ))
    var plain = ""
    if let parsed {
      var previous: PresentationIntent?
      for run in parsed.runs {
        // Full Markdown removes paragraph separators. Put a space between distinct blocks.
        if !plain.isEmpty, run.presentationIntent != previous {
          plain += " "
        }
        let isCode = run.inlinePresentationIntent?.contains(.code) == true
          || run.presentationIntent?.components.contains { component in
            if case .codeBlock = component.kind {
              return true
            }
            return false
          } == true
        let value = String(parsed[run.range].characters)
        // HTML is inert text. Keep literal tags inside code; strip actual tags after parsing autolinks.
        plain += isCode ? value : stripTags(value)
        previous = run.presentationIntent
      }
    } else {
      plain = stripTags(text)
    }
    let collapsed = plain.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    guard collapsed.utf8.count > maxOutputBytes else { return collapsed }
    return capped(collapsed, bytes: maxOutputBytes - 3) + "…"
  }

  private static func stripTags(_ text: String) -> String {
    text.replacingOccurrences(
      of: "<!--[^>]*-->|</?[A-Za-z][A-Za-z0-9-]*(?:\\s[^<>]*)?/?>", with: "", options: .regularExpression
    )
  }

  private static func capped(_ text: String, bytes limit: Int) -> String {
    var bytes = Array(text.utf8.prefix(limit))
    // A UTF-8 prefix can end inside a scalar. At most three trailing bytes need removing.
    while !bytes.isEmpty {
      if let result = String(bytes: bytes, encoding: .utf8) {
        return result
      }
      bytes.removeLast()
    }
    return ""
  }
}
