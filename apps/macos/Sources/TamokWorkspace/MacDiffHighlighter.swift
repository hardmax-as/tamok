import SwiftUI

/// Cheap, dependency-free syntax highlighting for diff lines in Tamok Workspace. One pass per line, no
/// grammar and no state across lines: comments, strings, numbers, keywords, type names, Markdown headings
/// and HTML tags/attributes. Unknown files stay plain. Lines longer than `maxLength` are never tokenised.
nonisolated struct MacDiffHighlighter: Equatable, Sendable {
  enum Token: Equatable, Sendable {
    case plain
    case keyword
    case string
    case comment
    case number
    case type
    case tag
    case attribute
    case heading
  }

  enum Language: String, CaseIterable, Sendable {
    case swift, typescript, zig, rust, python, go, json, markdown, shell, css, html
  }

  struct Run: Equatable, Sendable {
    let token: Token
    let text: Substring
  }

  static let maxLength = 600

  let language: Language

  init(language: Language) {
    self.language = language
  }

  /// Nil for files it does not recognise; those render as plain text.
  init?(path: String) {
    let name = (path as NSString).lastPathComponent.lowercased()
    let ext = (name as NSString).pathExtension
    if let language = Self.extensions[ext] ?? Self.fileNames[name] {
      self.language = language
    } else {
      return nil
    }
  }

  private static let extensions: [String: Language] = [
    "swift": .swift, "ts": .typescript, "tsx": .typescript, "js": .typescript, "jsx": .typescript,
    "mjs": .typescript, "cjs": .typescript, "mts": .typescript, "cts": .typescript,
    "zig": .zig, "zon": .zig, "rs": .rust, "py": .python, "pyi": .python, "go": .go,
    "json": .json, "jsonc": .json, "json5": .json, "md": .markdown, "markdown": .markdown, "mdx": .markdown,
    "sh": .shell, "bash": .shell, "zsh": .shell, "fish": .shell, "css": .css, "scss": .css, "less": .css,
    "html": .html, "htm": .html, "xml": .html, "svg": .html, "plist": .html, "vue": .html,
  ]

  private static let fileNames: [String: Language] = [
    ".zshrc": .shell, ".bashrc": .shell, ".profile": .shell, ".envrc": .shell,
  ]

  /// The line split into adjacent runs of one token kind; concatenating the runs returns the line.
  func runs(_ line: String) -> [Run] {
    guard !line.isEmpty else { return [] }
    guard line.count <= Self.maxLength else { return [Run(token: .plain, text: Substring(line))] }
    var scanner = MacDiffLineScanner(line: line, rules: MacDiffLanguageRules.rules(for: language))
    switch language {
    case .markdown: scanner.scanMarkdown()
    case .html: scanner.scanMarkup()
    default: scanner.scanCode()
    }
    return scanner.runs
  }

  func attributed(_ line: String, colorScheme: ColorScheme) -> AttributedString {
    var result = AttributedString()
    for run in runs(line) {
      var piece = AttributedString(run.text)
      if let color = MacDiffSyntaxPalette.color(run.token, colorScheme: colorScheme) {
        piece.foregroundColor = color
      }
      if run.token == .heading {
        piece.inlinePresentationIntent = .stronglyEmphasized
      }
      result += piece
    }
    return result
  }
}

/// Syntax colours tuned for both the dark and light diff surfaces and their green/red row tints.
nonisolated enum MacDiffSyntaxPalette {
  static func color(_ token: MacDiffHighlighter.Token, colorScheme: ColorScheme) -> Color? {
    let dark = colorScheme != .light
    switch token {
    case .plain:
      return nil
    case .keyword, .tag:
      return dark ? Color(red: 0.99, green: 0.50, blue: 0.70) : Color(red: 0.62, green: 0.12, blue: 0.46)
    case .string:
      return dark ? Color(red: 0.98, green: 0.78, blue: 0.50) : Color(red: 0.66, green: 0.26, blue: 0.04)
    case .comment:
      return dark ? Color(red: 0.58, green: 0.63, blue: 0.68) : Color(red: 0.40, green: 0.44, blue: 0.48)
    case .number:
      return dark ? Color(red: 0.80, green: 0.72, blue: 1.00) : Color(red: 0.36, green: 0.22, blue: 0.74)
    case .type:
      return dark ? Color(red: 0.46, green: 0.86, blue: 0.94) : Color(red: 0.04, green: 0.40, blue: 0.52)
    case .attribute:
      return dark ? Color(red: 0.60, green: 0.80, blue: 1.00) : Color(red: 0.14, green: 0.34, blue: 0.70)
    case .heading:
      return dark ? Color(red: 0.56, green: 0.78, blue: 0.98) : Color(red: 0.12, green: 0.30, blue: 0.62)
    }
  }
}
