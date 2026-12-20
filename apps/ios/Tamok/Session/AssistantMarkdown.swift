import Foundation

/// A small, bounded Markdown block parser for assistant replies (headings, paragraphs, lists, quotes,
/// fenced code, rules). Assistant text is untrusted: input is capped, inline Markdown goes through
/// Foundation's inline-only parser, and only plain `https://` links survive; `javascript:`, `file:`,
/// `http:`, custom schemes and images are reduced to plain text.
enum AssistantMarkdown {
  static let maxCharacters = 60000
  static let maxBlocks = 400
  static let maxCodeLines = 600
  static let maxInlineCharacters = 12000

  struct ListItem: Equatable {
    let depth: Int
    let marker: String
    let text: AttributedString
  }

  enum Block: Equatable {
    case heading(level: Int, text: AttributedString)
    case paragraph(AttributedString)
    case list([ListItem])
    case quote(AttributedString)
    case code(language: String?, code: String)
    case rule
  }

  struct Document: Equatable {
    var blocks: [Block] = []
    var truncated = false

    /// True when the reply has no Markdown structure or inline formatting, so it can render as plain text.
    var isPlainParagraph: Bool {
      guard blocks.count == 1, case let .paragraph(text) = blocks[0] else { return blocks.isEmpty }
      return text.runs.allSatisfy { $0.inlinePresentationIntent == nil && $0.link == nil }
    }
  }

  static func parse(_ text: String) -> Document {
    var document = Document()
    var source = text
    if source.count > maxCharacters {
      source = String(source.prefix(maxCharacters))
      document.truncated = true
    }
    let lines = source.replacingOccurrences(of: "\r\n", with: "\n").split(
      separator: "\n", omittingEmptySubsequences: false
    ).map(String.init)
    var parser = BlockParser(lines: lines)
    while let block = parser.next() {
      guard document.blocks.count < maxBlocks else {
        document.truncated = true
        break
      }
      document.blocks.append(block)
    }
    return document
  }

  /// Inline Markdown (bold, italic, code, links) with every non-`https` link and image removed.
  static func inline(_ text: String) -> AttributedString {
    let capped = String(text.prefix(maxInlineCharacters))
    let options = AttributedString.MarkdownParsingOptions(
      allowsExtendedAttributes: false,
      interpretedSyntax: .inlineOnlyPreservingWhitespace,
      failurePolicy: .returnPartiallyParsedIfPossible
    )
    var result = (try? AttributedString(markdown: capped, options: options)) ?? AttributedString(capped)
    for run in result.runs {
      if let link = run.link, !isSafeLink(link) {
        result[run.range].link = nil
      }
      if run.imageURL != nil {
        result[run.range].imageURL = nil
      }
    }
    return result
  }

  static func isSafeLink(_ url: URL) -> Bool {
    guard url.scheme?.lowercased() == "https", let host = url.host(), !host.isEmpty,
          url.user() == nil, url.password() == nil
    else { return false }
    return url.absoluteString.count <= 2048
  }

  /// A fence language reduced to a short safe label (`swift`, `ts`, `c++`), or nil.
  static func language(_ info: Substring) -> String? {
    let word = info.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
    let allowed = word.lowercased().filter { $0.isLetter || $0.isNumber || "+#._-".contains($0) }
    return allowed.isEmpty ? nil : String(allowed.prefix(20))
  }
}

/// Line-based block scanner; every loop consumes at least one line, so parsing is linear in the input.
private struct BlockParser {
  struct RawItem {
    let depth: Int
    let marker: String
    var text: String
  }

  let lines: [String]
  var index = 0

  mutating func next() -> AssistantMarkdown.Block? {
    while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
      index += 1
    }
    guard index < lines.count else { return nil }
    let line = lines[index]
    let trimmed = line.drop { $0 == " " }
    if let fence = Self.fence(trimmed) {
      return code(fence: fence, info: trimmed.dropFirst(fence.count))
    }
    if let heading = Self.heading(trimmed) {
      index += 1
      return .heading(level: heading.level, text: AssistantMarkdown.inline(heading.text))
    }
    if Self.isRule(trimmed) {
      index += 1
      return .rule
    }
    if trimmed.hasPrefix(">") {
      return quote()
    }
    if Self.listItem(line) != nil {
      return list()
    }
    return paragraph()
  }

  private mutating func code(fence: String, info: Substring) -> AssistantMarkdown.Block {
    index += 1
    var body: [String] = []
    while index < lines.count {
      let candidate = lines[index].drop { $0 == " " }
      if candidate.hasPrefix(fence), candidate.dropFirst(fence.count).allSatisfy({ $0 == fence.first }) {
        index += 1
        break
      }
      if body.count < AssistantMarkdown.maxCodeLines {
        body.append(lines[index])
      }
      index += 1
    }
    return .code(language: AssistantMarkdown.language(info), code: body.joined(separator: "\n"))
  }

  private mutating func quote() -> AssistantMarkdown.Block {
    var body: [String] = []
    while index < lines.count {
      let trimmed = lines[index].drop { $0 == " " }
      guard trimmed.hasPrefix(">") else { break }
      body.append(String(trimmed.dropFirst().drop { $0 == " " }))
      index += 1
    }
    return .quote(AssistantMarkdown.inline(body.joined(separator: "\n")))
  }

  private mutating func list() -> AssistantMarkdown.Block {
    var items: [RawItem] = []
    while index < lines.count {
      let line = lines[index]
      if let item = Self.listItem(line) {
        items.append(item)
      } else if !items.isEmpty, line.hasPrefix("  "), !line.trimmingCharacters(in: .whitespaces).isEmpty {
        items[items.count - 1].text += " " + line.trimmingCharacters(in: .whitespaces)
      } else {
        break
      }
      index += 1
    }
    return .list(items.map { .init(depth: $0.depth, marker: $0.marker, text: AssistantMarkdown.inline($0.text)) })
  }

  private mutating func paragraph() -> AssistantMarkdown.Block {
    var body: [String] = []
    while index < lines.count {
      let line = lines[index]
      let trimmed = line.drop { $0 == " " }
      if trimmed.isEmpty || (!body.isEmpty && startsBlock(line, trimmed: trimmed)) {
        break
      }
      body.append(line)
      index += 1
    }
    return .paragraph(AssistantMarkdown.inline(body.joined(separator: "\n")))
  }

  private func startsBlock(_ line: String, trimmed: Substring) -> Bool {
    Self.fence(trimmed) != nil || Self.heading(trimmed) != nil || trimmed.hasPrefix(">")
      || Self.listItem(line) != nil || Self.isRule(trimmed)
  }

  static func fence(_ trimmed: Substring) -> String? {
    for marker in ["```", "~~~"] where trimmed.hasPrefix(marker) {
      let char = marker.first ?? "`"
      return String(trimmed.prefix { $0 == char })
    }
    return nil
  }

  static func heading(_ trimmed: Substring) -> (level: Int, text: String)? {
    let hashes = trimmed.prefix { $0 == "#" }.count
    guard (1 ... 6).contains(hashes) else { return nil }
    let rest = trimmed.dropFirst(hashes)
    guard rest.isEmpty || rest.first == " " else { return nil }
    var text = rest.trimmingCharacters(in: .whitespaces)
    while text.hasSuffix("#") {
      text.removeLast()
    }
    return (hashes, text.trimmingCharacters(in: .whitespaces))
  }

  static func isRule(_ trimmed: Substring) -> Bool {
    let compact = trimmed.filter { $0 != " " }
    guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
    return compact.allSatisfy { $0 == first }
  }

  /// `- item`, `* item`, `+ item`, `1. item` or `1) item`, with depth from the indent.
  static func listItem(_ line: String) -> RawItem? {
    let indent = line.prefix { $0 == " " }.count
    let rest = line.dropFirst(indent)
    if let bullet = rest.first, "-*+".contains(bullet), rest.dropFirst().first == " " {
      return RawItem(depth: min(indent / 2, 4), marker: "•", text: String(rest.dropFirst(2)))
    }
    let digits = rest.prefix { $0.isNumber }
    guard (1 ... 9).contains(digits.count) else { return nil }
    let after = rest.dropFirst(digits.count)
    guard let delimiter = after.first, delimiter == "." || delimiter == ")", after.dropFirst().first == " " else {
      return nil
    }
    return RawItem(depth: min(indent / 2, 4), marker: "\(digits).", text: String(after.dropFirst(2)))
  }
}

extension DiffHighlighter {
  /// The highlighter for a fenced code block's language label, reusing the diff highlighter's grammars.
  init?(language: String?) {
    guard let language else { return nil }
    let aliases: [String: String] = [
      "swift": "swift", "typescript": "ts", "ts": "ts", "tsx": "tsx", "javascript": "js", "js": "js",
      "jsx": "jsx", "json": "json", "python": "py", "py": "py", "go": "go", "golang": "go", "rust": "rs",
      "rs": "rs", "zig": "rs", "kotlin": "kt", "java": "java", "c": "c", "cpp": "cpp", "c++": "cpp", "cs": "cs",
      "objc": "m", "ruby": "rb", "rb": "rb", "sh": "sh", "bash": "sh", "shell": "sh", "zsh": "zsh",
      "console": "sh", "yaml": "yaml", "yml": "yml", "toml": "toml", "dart": "dart", "scala": "scala",
    ]
    guard let ext = aliases[language.lowercased()] else { return nil }
    self.init(path: "snippet.\(ext)")
  }
}
