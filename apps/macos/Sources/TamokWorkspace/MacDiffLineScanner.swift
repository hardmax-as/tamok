import Foundation

/// Per-language lexical rules for `MacDiffHighlighter`.
nonisolated struct MacDiffLanguageRules: Sendable {
  var lineComments: [String] = []
  var blockComment: (open: String, close: String)?
  var quotes: Set<Character> = ["\"", "'"]
  var keywords: Set<String> = []
  /// Capitalised identifiers render as types (Swift, TypeScript, Rust, Go, Zig).
  var capitalizedTypes = false
  /// `$NAME` and `${NAME}` render as attributes (shell variables).
  var dollarVariables = false

  static func rules(for language: MacDiffHighlighter.Language) -> MacDiffLanguageRules {
    switch language {
    case .swift:
      MacDiffLanguageRules(
        lineComments: ["//"], blockComment: ("/*", "*/"), quotes: ["\""], keywords: swift, capitalizedTypes: true
      )
    case .typescript:
      MacDiffLanguageRules(
        lineComments: ["//"], blockComment: ("/*", "*/"), quotes: ["\"", "'", "`"], keywords: script,
        capitalizedTypes: true
      )
    case .zig:
      MacDiffLanguageRules(lineComments: ["//"], keywords: zig, capitalizedTypes: true)
    case .rust:
      MacDiffLanguageRules(lineComments: ["//"], blockComment: ("/*", "*/"), keywords: rust, capitalizedTypes: true)
    case .go:
      MacDiffLanguageRules(
        lineComments: ["//"], blockComment: ("/*", "*/"), quotes: ["\"", "'", "`"], keywords: go,
        capitalizedTypes: true
      )
    case .python:
      MacDiffLanguageRules(lineComments: ["#"], keywords: python)
    case .json:
      MacDiffLanguageRules(lineComments: ["//"], quotes: ["\""], keywords: ["true", "false", "null"])
    case .shell:
      MacDiffLanguageRules(lineComments: ["#"], keywords: shell, dollarVariables: true)
    case .css:
      MacDiffLanguageRules(blockComment: ("/*", "*/"), keywords: css)
    case .markdown, .html:
      MacDiffLanguageRules()
    }
  }

  static let swift: Set<String> = [
    "func", "let", "var", "if", "else", "guard", "return", "struct", "class", "enum", "case", "switch", "for",
    "in", "while", "import", "public", "private", "fileprivate", "internal", "static", "self", "Self", "init",
    "throws", "throw", "try", "await", "async", "actor", "extension", "protocol", "nil", "true", "false", "some",
    "any", "default", "where", "do", "catch", "defer", "break", "continue", "final", "override", "mutating",
    "nonisolated", "inout", "typealias", "associatedtype", "lazy", "weak", "unowned", "repeat", "is", "as",
  ]
  static let script: Set<String> = [
    "function", "const", "let", "var", "if", "else", "return", "import", "export", "from", "class", "new",
    "this", "async", "await", "try", "catch", "finally", "throw", "for", "of", "in", "while", "switch", "case",
    "default", "typeof", "instanceof", "interface", "type", "extends", "implements", "null", "undefined", "true",
    "false", "break", "continue", "enum", "readonly", "public", "private", "protected", "static", "as", "yield",
  ]
  static let zig: Set<String> = [
    "const", "var", "fn", "pub", "return", "if", "else", "while", "for", "switch", "struct", "enum", "union",
    "error", "try", "catch", "defer", "errdefer", "comptime", "inline", "export", "extern", "null", "undefined",
    "true", "false", "orelse", "and", "or", "break", "continue", "test", "usingnamespace", "anytype", "void",
  ]
  static let rust: Set<String> = [
    "fn", "let", "mut", "if", "else", "match", "return", "struct", "enum", "impl", "trait", "pub", "use", "mod",
    "crate", "self", "Self", "super", "for", "in", "while", "loop", "break", "continue", "const", "static",
    "async", "await", "move", "ref", "where", "type", "dyn", "unsafe", "true", "false", "as", "None", "Some",
  ]
  static let go: Set<String> = [
    "func", "var", "const", "if", "else", "return", "struct", "interface", "type", "package", "import", "for",
    "range", "switch", "case", "default", "go", "defer", "select", "chan", "map", "nil", "true", "false",
    "break", "continue", "fallthrough", "goto",
  ]
  static let python: Set<String> = [
    "def", "class", "if", "elif", "else", "return", "import", "from", "for", "in", "while", "with", "as", "try",
    "except", "finally", "raise", "None", "True", "False", "lambda", "yield", "self", "and", "or", "not", "is",
    "pass", "break", "continue", "global", "nonlocal", "async", "await", "assert", "del",
  ]
  static let shell: Set<String> = [
    "if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while", "until", "case", "esac", "function",
    "return", "local", "export", "readonly", "set", "unset", "echo", "exit", "source", "shift", "trap",
  ]
  static let css: Set<String> = [
    "@media", "@import", "@supports", "@keyframes", "@font-face", "@layer", "!important", "inherit", "initial",
    "none", "auto",
  ]
}

/// Single-line tokenizer that appends adjacent same-token runs.
nonisolated struct MacDiffLineScanner {
  let line: String
  let rules: MacDiffLanguageRules
  private(set) var runs: [MacDiffHighlighter.Run] = []
  private var index: String.Index

  init(line: String, rules: MacDiffLanguageRules) {
    self.line = line
    self.rules = rules
    index = line.startIndex
  }

  mutating func scanCode() {
    while index < line.endIndex {
      let rest = line[index...]
      if rules.lineComments.contains(where: { rest.hasPrefix($0) }) {
        emit(.comment, until: line.endIndex)
      } else if let block = rules.blockComment, rest.hasPrefix(block.open) {
        let searchStart = line.index(index, offsetBy: block.open.count)
        emit(.comment, until: line[searchStart...].range(of: block.close)?.upperBound ?? line.endIndex)
      } else {
        scanCodeToken(rest)
      }
    }
  }

  private mutating func scanCodeToken(_ rest: Substring) {
    let character = line[index]
    if rules.quotes.contains(character) {
      emit(.string, until: stringEnd(quote: character))
    } else if character.isNumber {
      emit(.number, until: rest.firstIndex { !($0.isNumber || $0.isLetter || $0 == "." || $0 == "_") } ?? line.endIndex)
    } else if rules.dollarVariables, character == "$" {
      let end = rest.dropFirst().firstIndex { !($0.isLetter || $0.isNumber || "_{}".contains($0)) } ?? line.endIndex
      emit(.attribute, until: end)
    } else if character.isLetter || character == "_" || character == "@" || character == "#" || character == "!" {
      let end = rest.dropFirst().firstIndex { !($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
        ?? line.endIndex
      let word = String(line[index ..< end])
      emit(classify(word), until: end)
    } else {
      emit(.plain, until: line.index(after: index))
    }
  }

  private func classify(_ word: String) -> MacDiffHighlighter.Token {
    if rules.keywords.contains(word) {
      return .keyword
    }
    if word.hasPrefix("@") || word.hasPrefix("#"), word.count > 1 {
      return .keyword
    }
    if rules.capitalizedTypes, let first = word.first, first.isUppercase {
      return .type
    }
    return .plain
  }

  mutating func scanMarkdown() {
    let trimmed = line.drop { $0 == " " }
    if trimmed.hasPrefix("#") {
      emit(.heading, until: line.endIndex)
      return
    }
    if trimmed.hasPrefix(">") {
      emit(.comment, until: line.endIndex)
      return
    }
    if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
      emit(.string, until: line.endIndex)
      return
    }
    while index < line.endIndex {
      let character = line[index]
      if character == "`" {
        emit(.string, until: stringEnd(quote: "`"))
      } else if character == "*" || character == "_", line[index...].hasPrefix(String(repeating: character, count: 2)) {
        emit(.keyword, until: line.index(index, offsetBy: 2))
      } else {
        emit(.plain, until: line.index(after: index))
      }
    }
  }

  mutating func scanMarkup() {
    var insideTag = false
    while index < line.endIndex {
      let rest = line[index...]
      let character = line[index]
      if rest.hasPrefix("<!--") {
        emit(.comment, until: rest.range(of: "-->")?.upperBound ?? line.endIndex)
      } else if character == "<" {
        let end = rest.dropFirst().firstIndex { !($0.isLetter || $0.isNumber || "/!?:-_".contains($0)) }
          ?? line.endIndex
        emit(.tag, until: end)
        insideTag = true
      } else if character == ">" {
        emit(.tag, until: line.index(after: index))
        insideTag = false
      } else if insideTag, character == "\"" || character == "'" {
        emit(.string, until: stringEnd(quote: character))
      } else if insideTag, character.isLetter {
        let end = rest.firstIndex { !($0.isLetter || $0.isNumber || ":-_".contains($0)) } ?? line.endIndex
        emit(.attribute, until: end)
      } else {
        emit(.plain, until: line.index(after: index))
      }
    }
  }

  /// The index after the closing quote (a backslash escapes), or the end of the line.
  private func stringEnd(quote: Character) -> String.Index {
    var cursor = line.index(after: index)
    var escaped = false
    while cursor < line.endIndex {
      let character = line[cursor]
      if escaped {
        escaped = false
      } else if character == "\\" {
        escaped = true
      } else if character == quote {
        return line.index(after: cursor)
      }
      cursor = line.index(after: cursor)
    }
    return line.endIndex
  }

  private mutating func emit(_ token: MacDiffHighlighter.Token, until end: String.Index) {
    let safeEnd = max(end, line.index(after: index))
    let text = line[index ..< safeEnd]
    if let last = runs.last, last.token == token, last.text.endIndex == text.startIndex {
      runs[runs.count - 1] = MacDiffHighlighter.Run(token: token, text: line[last.text.startIndex ..< safeEnd])
    } else {
      runs.append(MacDiffHighlighter.Run(token: token, text: text))
    }
    index = safeEnd
  }
}
