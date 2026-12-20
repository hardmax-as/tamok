import AppKit
import Foundation
import Observation
import SwiftUI

/// A single inline review comment staged in the Mac Workspace inspector (TAM-247).
nonisolated struct InspectorDiffComment: Identifiable, Equatable, Sendable {
  static let maxBodyCharacters = 2000
  static let maxPathCharacters = 512

  let id: UUID
  let path: String
  let startLine: Int?
  let endLine: Int?
  let body: String
  /// Diff side the comment is pinned to (nil for file-level, preview or legacy comments).
  let side: DiffCommentSide?
  /// Resolved comments stay visible (dimmed) but are left out of the notes sent to an agent.
  var isResolved = false

  init(
    id: UUID = UUID(),
    path: String,
    startLine: Int? = nil,
    endLine: Int? = nil,
    body: String,
    side: DiffCommentSide? = nil
  ) {
    self.id = id
    self.side = side
    self.path = Self.sanitizeSingleLine(path, limit: Self.maxPathCharacters)
    if let startLine, startLine >= 1 {
      self.startLine = startLine
      self.endLine = max(startLine, endLine ?? startLine)
    } else {
      self.startLine = nil
      self.endLine = nil
    }
    self.body = Self.sanitizeBody(body, limit: Self.maxBodyCharacters)
  }

  var isEmpty: Bool {
    body.isEmpty || path.isEmpty
  }

  var locationLabel: String {
    guard let startLine else { return path }
    if let endLine, endLine > startLine {
      return "\(path):\(startLine)-\(endLine)"
    }
    return "\(path):\(startLine)"
  }

  /// True when this comment is pinned to `line` on `side` of `path` in a diff.
  func isPinned(path: String, side: DiffCommentSide, line: Int) -> Bool {
    guard self.path == path, startLine == line else { return false }
    return (self.side ?? .new) == side
  }

  var formattedMarkdown: String {
    let indented = body.replacingOccurrences(of: "\n", with: "\n  ")
    return "- `\(locationLabel)` — \(indented)"
  }

  static func sanitizeSingleLine(_ text: String, limit: Int) -> String {
    let cleaned = text
      .replacingOccurrences(of: "\r\n", with: " ")
      .replacingOccurrences(of: "\r", with: " ")
      .replacingOccurrences(of: "\n", with: " ")
    let scalars = cleaned.unicodeScalars.filter { scalar in
      scalar.value >= 32 && !(127 ... 159).contains(scalar.value)
    }
    return String(String(scalars).trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
  }

  static func sanitizeBody(_ text: String, limit: Int) -> String {
    let normalized = text
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
    let scalars = normalized.unicodeScalars.filter { scalar in
      scalar.value == 10 || scalar.value == 9 || (scalar.value >= 32 && !(127 ... 159).contains(scalar.value))
    }
    return String(String(scalars).trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
  }
}

/// Review tray holding staged inline comments for one `WorkspaceInspector` instance (TAM-247).
@Observable
final class InspectorDiffCommentTray {
  private(set) var comments: [InspectorDiffComment] = []

  var count: Int {
    comments.count
  }

  var isEmpty: Bool {
    comments.isEmpty
  }

  var openCount: Int {
    comments.count { !$0.isResolved }
  }

  @discardableResult
  func add(_ comment: InspectorDiffComment) -> Bool {
    guard !comment.isEmpty else { return false }
    comments.append(comment)
    return true
  }

  func remove(id: UUID) {
    comments.removeAll { $0.id == id }
  }

  func clear() {
    comments.removeAll()
  }

  func setResolved(id: UUID, _ resolved: Bool) {
    guard let index = comments.firstIndex(where: { $0.id == id }) else { return }
    comments[index].isResolved = resolved
  }

  /// Comments pinned to one diff line, in the order they were staged.
  func pinned(path: String, side: DiffCommentSide, line: Int) -> [InspectorDiffComment] {
    comments.filter { $0.isPinned(path: path, side: side, line: line) }
  }

  /// Open (unresolved) notes only: resolved comments are done and are not sent to an agent.
  func formattedNotes() -> String {
    comments.filter { !$0.isResolved }.map(\.formattedMarkdown).joined(separator: "\n")
  }

  func terminalInsertionPayload(bracketedPaste: Bool) -> String {
    Self.terminalInsertionPayload(text: formattedNotes(), bracketedPaste: bracketedPaste)
  }

  /// Prepares review notes for insertion into a terminal without ever pressing Enter.
  /// - In bracketed-paste mode, wraps multi-line notes in `\u{1B}[200~`…`\u{1B}[201~` with no trailing newline.
  /// - Otherwise flattens newlines so no `\r` or `\n` is ever emitted to the PTY.
  nonisolated static func terminalInsertionPayload(text: String, bracketedPaste: Bool) -> String {
    let normalized = text
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
    let scalars = normalized.unicodeScalars.filter { scalar in
      scalar.value == 10 || scalar.value == 9 || (scalar.value >= 32 && !(127 ... 159).contains(scalar.value))
    }
    var trimmed = String(scalars)
    while trimmed.last == "\n" || trimmed.last == "\r" {
      trimmed.removeLast()
    }
    guard !trimmed.isEmpty else { return "" }
    if bracketedPaste {
      return "\u{1B}[200~" + trimmed + "\u{1B}[201~"
    }
    return trimmed
      .split(separator: "\n", omittingEmptySubsequences: true)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .joined(separator: " ; ")
  }
}

/// Associates one `InspectorDiffCommentTray` with each live `WorkspaceInspector` without retaining it.
private enum InspectorReviewTrayRegistry {
  @MainActor private static let trays = NSMapTable<WorkspaceInspector, InspectorDiffCommentTray>.weakToStrongObjects()

  @MainActor static func tray(for inspector: WorkspaceInspector) -> InspectorDiffCommentTray {
    if let existing = trays.object(forKey: inspector) {
      return existing
    }
    let created = InspectorDiffCommentTray()
    trays.setObject(created, forKey: inspector)
    return created
  }
}

extension WorkspaceInspector {
  var reviewTray: InspectorDiffCommentTray {
    InspectorReviewTrayRegistry.tray(for: self)
  }
}

extension Workspace {
  /// Inserts staged review notes into the currently focused local terminal without pressing Enter (TAM-247).
  /// Runs only from an explicit click on "Insert into Active Terminal".
  @discardableResult
  func insertReviewNotesIntoActiveTerminal(_ tray: InspectorDiffCommentTray) -> Bool {
    insertTextIntoActiveTerminal(tray.formattedNotes())
  }

  /// Pastes `text` into the focused local terminal without pressing Enter. Only call from an explicit click.
  @discardableResult
  func insertTextIntoActiveTerminal(_ text: String) -> Bool {
    guard let shell = localShell(selection), let terminal = local?.attachment(for: shell.id) else {
      return false
    }
    let bracketed = terminal.renderer.terminalInputStateSnapshot()?.bracketedPasteMode ?? false
    let payload = InspectorDiffCommentTray.terminalInsertionPayload(text: text, bracketedPaste: bracketed)
    guard !payload.isEmpty else { return false }
    if !terminal.hasKeyboardFocus {
      _ = terminal.window?.makeFirstResponder(terminal)
    }
    guard terminal.acceptsInput(), terminal.hasKeyboardFocus else { return false }
    terminal.onInput?(Data(payload.utf8))
    return true
  }
}

/// Target line or file for the compact macOS inspector comment popover.
struct InspectorCommentTarget: Identifiable, Equatable {
  let id = UUID()
  let path: String
  let line: Int?
  let snippet: String?
  var side: DiffCommentSide?
}

/// Clickable line-numbered file preview allowing inline comment staging on any line (TAM-247).
struct InspectorPreviewLinesView: View {
  let relativePath: String
  let content: String
  let truncated: Bool
  let size: Int64
  let onSelectLine: (InspectorCommentTarget) -> Void

  private var lines: [String] {
    content.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
  }

  var body: some View {
    ScrollView([.vertical, .horizontal]) {
      LazyVStack(alignment: .leading, spacing: 1) {
        ForEach(Array(lines.enumerated()), id: \.offset) { offset, line in
          let lineNumber = offset + 1
          Button {
            onSelectLine(InspectorCommentTarget(path: relativePath, line: lineNumber, snippet: line))
          } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
              Text(verbatim: "\(lineNumber)")
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.tertiary)
                .frame(minWidth: 28, alignment: .trailing)
              Text(verbatim: line.isEmpty ? " " : line)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .help("Add review comment on line \(lineNumber)")
        }
        if truncated {
          let formatted = WorkspaceLocale.fileBytes(size)
          Text(verbatim: "Preview truncated at 64 KB (\(formatted) total).")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.top, 6)
        }
      }
      .padding(8)
    }
  }
}

/// Compact popover/sheet for staging an inline comment in the Mac inspector.
struct InspectorCommentComposerSheet: View {
  let target: InspectorCommentTarget
  let onStage: (InspectorDiffComment) -> Void
  let onCancel: () -> Void

  @State private var commentText = ""

  private var previewComment: InspectorDiffComment {
    InspectorDiffComment(path: target.path, startLine: target.line, body: commentText, side: target.side)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Add Review Comment")
        .font(.headline)
      Text(verbatim: previewComment.locationLabel)
        .font(.system(.caption, design: .monospaced))
        .foregroundStyle(.secondary)
        .lineLimit(2)
      if let snippet = target.snippet?.trimmingCharacters(in: .whitespacesAndNewlines), !snippet.isEmpty {
        Text(verbatim: snippet)
          .font(.system(.caption2, design: .monospaced))
          .foregroundStyle(.tertiary)
          .lineLimit(2)
      }
      TextEditor(text: $commentText)
        .font(.callout)
        .frame(height: 84)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.white.opacity(0.14)))
        .accessibilityIdentifier("inspector.comment.editor")
      HStack {
        Text("Staged locally; nothing is sent until you act.")
          .font(.caption2)
          .foregroundStyle(.secondary)
        Spacer()
        Button("Cancel", action: onCancel)
        Button("Stage") {
          let comment = previewComment
          guard !comment.isEmpty else { return }
          onStage(comment)
        }
        .buttonStyle(.borderedProminent)
        .disabled(previewComment.isEmpty)
        .accessibilityIdentifier("inspector.comment.stage")
      }
    }
    .padding(14)
    .frame(width: 340)
  }
}
