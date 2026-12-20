import Foundation
import SwiftUI

/// Cheap syntax highlighting for diff lines (TAM-23): one pass per line, no grammar. Comments, string literals,
/// numbers and a short keyword list per language, picked by file extension. Anything it does not know stays
/// plain ink. Lines longer than `maxLength` are not highlighted (the host caps them anyway).
struct DiffHighlighter {
  enum Token: Equatable {
    case plain
    case keyword
    case string
    case comment
    case number
  }

  static let maxLength = 400

  let lineComment: [String]
  let keywords: Set<String>

  /// Nil for files it does not know (Markdown, text, unknown extensions): those stay plain.
  init?(path: String) {
    switch (path as NSString).pathExtension.lowercased() {
    case "swift":
      self.init(lineComment: ["//"], keywords: Self.swift)
    case "ts", "tsx", "js", "jsx", "mjs", "cjs":
      self.init(lineComment: ["//"], keywords: Self.script)
    case "go", "rs", "kt", "java", "c", "h", "cc", "cpp", "m", "cs", "scala", "dart":
      self.init(lineComment: ["//"], keywords: Self.cFamily)
    case "py", "rb", "sh", "bash", "zsh", "yml", "yaml", "toml":
      self.init(lineComment: ["#"], keywords: Self.scriptHash)
    case "json":
      self.init(lineComment: [], keywords: ["true", "false", "null"])
    default:
      return nil
    }
  }

  init(lineComment: [String], keywords: Set<String>) {
    self.lineComment = lineComment
    self.keywords = keywords
  }

  /// The line split into runs of one token kind.
  func tokens(_ line: String) -> [(Token, Substring)] {
    guard line.count <= Self.maxLength else { return [(.plain, Substring(line))] }
    var runs: [(Token, Substring)] = []
    var index = line.startIndex
    while index < line.endIndex {
      let rest = line[index...]
      if lineComment.contains(where: { rest.hasPrefix($0) }) {
        runs.append((.comment, rest))
        break
      }
      let character = line[index]
      let end: String.Index
      let token: Token
      if character == "\"" || character == "'" || character == "`" {
        end = Self.stringEnd(in: line, from: index, quote: character)
        token = .string
      } else if character.isNumber {
        end = rest.firstIndex { !($0.isNumber || $0 == "." || $0 == "_" || $0.isLetter) } ?? line.endIndex
        token = .number
      } else if character.isLetter || character == "_" || character == "@" || character == "#" {
        end = rest.dropFirst().firstIndex { !($0.isLetter || $0.isNumber || $0 == "_") } ?? line.endIndex
        token = keywords.contains(String(line[index ..< end])) ? .keyword : .plain
      } else {
        end = line.index(after: index)
        token = .plain
      }
      Self.append(token, line[index ..< end], to: &runs)
      index = end
    }
    return runs
  }

  func attributed(_ line: String) -> AttributedString {
    var result = AttributedString()
    for (token, text) in tokens(line) {
      var run = AttributedString(text)
      if let color = Self.color(token) {
        run.foregroundColor = color.color
      }
      result += run
    }
    return result
  }

  /// Status colours that already meet AA on the page and card (`PaletteContrastTests`); the diff's line tints
  /// are checked too (`DiffHighlighterTests.syntaxColoursStayReadableOnTheLineTints`).
  static func color(_ token: Token) -> Palette.Token? {
    switch token {
    case .plain: nil
    case .keyword: .glacier
    case .string: .working
    case .comment: .inkSecondary
    case .number: .needsYou
    }
  }

  private static func append(_ token: Token, _ text: Substring, to runs: inout [(Token, Substring)]) {
    if let last = runs.last, last.0 == token, last.1.endIndex == text.startIndex {
      runs[runs.count - 1].1 = last.1.base[last.1.startIndex ..< text.endIndex]
    } else {
      runs.append((token, text))
    }
  }

  /// The index after the closing quote (a backslash escapes), or the end of the line.
  private static func stringEnd(in line: String, from start: String.Index, quote: Character) -> String.Index {
    var index = line.index(after: start)
    var escaped = false
    while index < line.endIndex {
      let character = line[index]
      if escaped {
        escaped = false
      } else if character == "\\" {
        escaped = true
      } else if character == quote {
        return line.index(after: index)
      }
      index = line.index(after: index)
    }
    return line.endIndex
  }

  static let swift: Set<String> = [
    "func", "let", "var", "if", "else", "guard", "return", "struct", "class", "enum", "case", "switch", "for",
    "in", "while", "import", "public", "private", "internal", "static", "self", "Self", "init", "throws", "throw",
    "try", "await", "async", "actor", "extension", "protocol", "nil", "true", "false", "some", "any", "default",
    "@Observable", "@MainActor", "where", "do", "catch", "defer", "break", "continue", "final",
  ]
  static let script: Set<String> = [
    "function", "const", "let", "var", "if", "else", "return", "import", "export", "from", "class", "new", "this",
    "async", "await", "try", "catch", "throw", "for", "of", "in", "while", "switch", "case", "default", "typeof",
    "interface", "type", "extends", "implements", "null", "undefined", "true", "false", "break", "continue",
  ]
  static let cFamily: Set<String> = [
    "func", "fn", "let", "mut", "var", "val", "if", "else", "return", "struct", "class", "enum", "match", "for",
    "while", "import", "package", "pub", "public", "private", "static", "const", "void", "int", "nil", "null",
    "true", "false", "new", "impl", "use", "type", "interface", "switch", "case", "default", "go", "defer",
  ]
  static let scriptHash: Set<String> = [
    "def", "class", "if", "elif", "else", "return", "import", "from", "for", "in", "while", "with", "as", "try",
    "except", "raise", "None", "True", "False", "true", "false", "null", "end", "do", "then", "fi", "function",
    "lambda", "yield", "self", "and", "or", "not", "module", "require", "echo", "export", "local",
  ]
}
