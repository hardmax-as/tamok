import Foundation
import TamokProtocol

/// A single inline diff review comment anchored to `path:line` (TAM-247). Comments wait in the session's
/// `DiffReviewTray` until the user adds them to a reply; nothing here ever sends text to the session.
/// Paths, quoted lines and bodies are untrusted session data: control characters are stripped and every field is
/// capped, so a comment cannot carry terminal escapes or an unbounded payload into the composer.
nonisolated struct DiffReviewComment: Identifiable, Equatable, Sendable {
  static let maxBodyCharacters = 2000
  static let maxPathCharacters = 512
  static let maxSnippetCharacters = 240

  /// The kind of diff line the comment sits on. A removed line is numbered in the old file, so the note says so.
  enum LineKind: String, Equatable, Sendable {
    case added
    case removed
    case context
  }

  let id: UUID
  let path: String
  let startLine: Int
  let endLine: Int
  let snippet: String?
  let kind: LineKind?
  let body: String

  init(
    id: UUID = UUID(),
    path: String,
    startLine: Int,
    endLine: Int? = nil,
    snippet: String? = nil,
    kind: LineKind? = nil,
    body: String
  ) {
    self.id = id
    self.path = Self.sanitizeSingleLine(path, limit: Self.maxPathCharacters)
    let clampedStart = max(1, startLine)
    self.startLine = clampedStart
    self.endLine = max(clampedStart, endLine ?? clampedStart)
    if let snippet {
      let clean = Self.sanitizeSingleLine(snippet, limit: Self.maxSnippetCharacters)
      self.snippet = clean.isEmpty ? nil : clean
    } else {
      self.snippet = nil
    }
    self.kind = kind
    self.body = Self.sanitizeBody(body, limit: Self.maxBodyCharacters)
  }

  var isEmpty: Bool {
    body.isEmpty || path.isEmpty
  }

  /// The diff line this comment is attached to: one comment per line, shown under it.
  var anchor: DiffCommentAnchor {
    DiffCommentAnchor(sanitizedPath: path, line: startLine, removed: kind == .removed)
  }

  var locationLabel: String {
    if startLine == endLine {
      "\(path):\(startLine)"
    } else {
      "\(path):\(startLine)-\(endLine)"
    }
  }

  /// The same `- \`path:line\` — comment` line the Mac Workspace inspector writes, followed by the quoted diff line
  /// when there is one (`  > + let count = 1`). Body lines are indented so the note stays one list item.
  var formattedMarkdown: String {
    let indentedBody = body.replacingOccurrences(of: "\n", with: "\n  ")
    let removedNote = kind == .removed ? " (removed line)" : ""
    var note = "- `\(locationLabel)`\(removedNote) — \(indentedBody)"
    if let snippet {
      note += "\n  > \(quoteMarker)\(snippet)"
    }
    return note
  }

  /// A copy with a new body and end line that keeps the id and the anchor, for editing a saved comment.
  func edited(body: String, endLine: Int) -> DiffReviewComment {
    DiffReviewComment(
      id: id, path: path, startLine: startLine, endLine: endLine, snippet: snippet, kind: kind, body: body
    )
  }

  private var quoteMarker: String {
    switch kind {
    case .added: "+ "
    case .removed: "- "
    case .context, nil: ""
    }
  }

  /// Appends a formatted comment to an existing composer draft without overwriting prior text.
  static func append(_ comment: DiffReviewComment, to draft: String) -> String {
    guard !comment.isEmpty else { return draft }
    return append(note: comment.formattedMarkdown, to: draft)
  }

  /// Appends a block of review notes to a draft: on its own line after any text the user already typed.
  static func append(note: String, to draft: String) -> String {
    guard !note.isEmpty else { return draft }
    if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return note
    }
    return draft.hasSuffix("\n") ? draft + note : draft + "\n" + note
  }

  static func sanitizeSingleLine(_ text: String, limit: Int) -> String {
    let cleaned = text
      .replacingOccurrences(of: "\r\n", with: " ")
      .replacingOccurrences(of: "\r", with: " ")
      .replacingOccurrences(of: "\n", with: " ")
    let scalars = cleaned.unicodeScalars.filter { scalar in
      scalar.value >= 32 && !(127 ... 159).contains(scalar.value)
    }
    let trimmed = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
    return String(trimmed.prefix(limit))
  }

  static func sanitizeBody(_ text: String, limit: Int) -> String {
    let normalized = text
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
    let scalars = normalized.unicodeScalars.filter { scalar in
      scalar.value == 10 || scalar.value == 9 || (scalar.value >= 32 && !(127 ... 159).contains(scalar.value))
    }
    let trimmed = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
    return String(trimmed.prefix(limit))
  }
}

/// Identifies one commentable diff line: the file, the line number and whether it is numbered in the old file
/// (a removed line) or the new one (an added or context line), so `- 9` and `+ 9` never share a comment.
nonisolated struct DiffCommentAnchor: Hashable, Sendable {
  let path: String
  let line: Int
  let removed: Bool

  fileprivate init(sanitizedPath: String, line: Int, removed: Bool) {
    path = sanitizedPath
    self.line = line
    self.removed = removed
  }

  /// The anchor of a code line in a diff; nil for hunk headers, meta lines and lines without a number.
  init?(path: String, line: DiffLine) {
    guard let kind = DiffReviewComment.LineKind(line.kind), let number = line.newLine ?? line.oldLine, number >= 1
    else { return nil }
    self.init(
      sanitizedPath: DiffReviewComment.sanitizeSingleLine(path, limit: DiffReviewComment.maxPathCharacters),
      line: number,
      removed: kind == .removed
    )
  }
}

extension DiffReviewComment.LineKind {
  /// The comment kind for a diff line; nil for lines that cannot carry a comment.
  nonisolated init?(_ kind: DiffLine.Kind) {
    switch kind {
    case .added: self = .added
    case .removed: self = .removed
    case .context: self = .context
    case .hunk, .meta, .unknown: return nil
    }
  }
}

/// The tapped diff line passed into `DiffCommentSheet`.
struct DiffLineTarget: Identifiable, Equatable {
  let id = UUID()
  let path: String
  let startLine: Int
  let maxLine: Int
  let snippet: String
  let kind: DiffReviewComment.LineKind
  let anchor: DiffCommentAnchor

  init?(path: String, line: DiffLine, maxLine: Int? = nil) {
    guard let kind = DiffReviewComment.LineKind(line.kind),
          let anchor = DiffCommentAnchor(path: path, line: line)
    else {
      return nil
    }
    self.path = path
    startLine = anchor.line
    self.maxLine = max(anchor.line, maxLine ?? anchor.line)
    snippet = line.text
    self.kind = kind
    self.anchor = anchor
  }

  static func maxLineNumber(in lines: [DiffLine]) -> Int? {
    lines.compactMap { $0.newLine ?? $0.oldLine }.max()
  }

  /// A new comment on this line, or `existing` edited, with the given body and end line.
  func comment(body: String, endLine: Int, editing existing: DiffReviewComment?) -> DiffReviewComment {
    if let existing {
      return existing.edited(body: body, endLine: endLine)
    }
    return DiffReviewComment(
      path: path, startLine: startLine, endLine: endLine, snippet: snippet, kind: kind, body: body
    )
  }
}
