import SwiftUI

/// Key for review comments pinned to one side and line of a file diff.
struct DiffPinKey: Hashable {
  let side: DiffCommentSide
  let line: Int
}

/// Shared rendering inputs for unified and split diff rows.
struct DiffRowContext {
  let path: String
  let highlighter: MacDiffHighlighter?
  let colorScheme: ColorScheme
  let reduceTransparency: Bool
  let matches: Set<Int>
  let currentMatch: Int?
  let pins: [DiffPinKey: [InspectorDiffComment]]
  let onSelectLine: (InspectorCommentTarget) -> Void
  let onResolve: (UUID, Bool) -> Void
  let onDelete: (UUID) -> Void

  static func pins(for path: String, in comments: [InspectorDiffComment]) -> [DiffPinKey: [InspectorDiffComment]] {
    var result: [DiffPinKey: [InspectorDiffComment]] = [:]
    for comment in comments where comment.path == path {
      guard let line = comment.startLine else { continue }
      result[DiffPinKey(side: comment.side ?? .new, line: line), default: []].append(comment)
    }
    return result
  }

  func pinned(_ line: WorktreeDiffLine) -> [InspectorDiffComment] {
    guard let anchor = line.commentAnchor else { return [] }
    return pins[DiffPinKey(side: anchor.side, line: anchor.line)] ?? []
  }

  func code(_ line: WorktreeDiffLine) -> Text {
    let text = line.text.isEmpty ? " " : line.text
    guard let highlighter, line.kind != .hunk, line.kind != .meta else { return Text(verbatim: text) }
    return Text(highlighter.attributed(text, colorScheme: colorScheme))
  }

  func matchBackground(_ line: WorktreeDiffLine) -> Color {
    if currentMatch == line.id {
      return Color.yellow.opacity(colorScheme == .light ? 0.42 : 0.34)
    }
    if matches.contains(line.id) {
      return Color.yellow.opacity(colorScheme == .light ? 0.18 : 0.14)
    }
    return .clear
  }
}

/// A hunk (`@@ … @@`) or meta header spanning the full diff width.
struct DiffHeaderRow: View {
  let line: WorktreeDiffLine
  let context: DiffRowContext

  var body: some View {
    Text(verbatim: line.text)
      .font(.system(.caption2, design: .monospaced))
      .foregroundStyle(.secondary)
      .padding(.horizontal, 14)
      .padding(.vertical, 3)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(context.matchBackground(line))
      .background(DiffInspectorPalette.rowBackground(
        line.kind, colorScheme: context.colorScheme, reduceTransparency: context.reduceTransparency
      ))
      .accessibilityLabel(Text(verbatim: "Hunk \(line.text)"))
  }
}

/// One code line: optional line-number gutters, +/- marker, highlighted code; clicking stages a comment.
struct DiffCodeLineRow: View {
  let line: WorktreeDiffLine
  let context: DiffRowContext
  var showsOldNumber = true
  var showsNewNumber = true
  var wraps = false

  var body: some View {
    if let target = line.commentTarget(for: context.path) {
      Button {
        context.onSelectLine(target)
      } label: {
        content
      }
      .buttonStyle(.plain)
      .help(target.line.map { "Add review comment on line \($0)" } ?? "Add review comment")
    } else {
      content
    }
  }

  private var content: some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      if showsOldNumber {
        gutter(line.oldLine)
      }
      if showsNewNumber {
        gutter(line.newLine)
      }
      Text(verbatim: marker)
        .font(.system(.caption, design: .monospaced).weight(.semibold))
        .foregroundStyle(DiffInspectorPalette.markerColor(line.kind, colorScheme: context.colorScheme))
        .frame(width: 10, alignment: .center)
      context.code(line)
        .font(.system(.caption, design: .monospaced))
        .foregroundStyle(.primary)
        .fixedSize(horizontal: !wraps, vertical: wraps)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 6)
    .padding(.vertical, 1)
    .frame(maxHeight: wraps ? .infinity : nil, alignment: .topLeading)
    .background(context.matchBackground(line))
    .background(DiffInspectorPalette.rowBackground(
      line.kind, colorScheme: context.colorScheme, reduceTransparency: context.reduceTransparency
    ))
    .contentShape(Rectangle())
  }

  private var marker: String {
    switch line.kind {
    case .added: "+"
    case .removed: "-"
    default: " "
    }
  }

  private func gutter(_ number: Int?) -> some View {
    Text(verbatim: number.map(String.init) ?? "")
      .font(.system(.caption2, design: .monospaced))
      .foregroundStyle(.tertiary)
      .frame(width: 32, alignment: .trailing)
  }
}

/// Empty placeholder cell on the side of a split row that has no line.
struct DiffEmptyCell: View {
  let colorScheme: ColorScheme

  var body: some View {
    Rectangle()
      .fill((colorScheme == .light ? Color.black : Color.white).opacity(0.03))
      .frame(maxWidth: .infinity, minHeight: 16)
  }
}

/// Review comments pinned directly under the commented diff line, with Resolve and Delete.
struct DiffPinnedCommentsView: View {
  let comments: [InspectorDiffComment]
  let context: DiffRowContext

  var body: some View {
    if !comments.isEmpty {
      VStack(alignment: .leading, spacing: 4) {
        ForEach(comments) { comment in
          row(comment)
        }
      }
      .padding(.leading, 44)
      .padding(.trailing, 10)
      .padding(.vertical, 4)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func row(_ comment: InspectorDiffComment) -> some View {
    HStack(alignment: .top, spacing: 6) {
      Image(systemName: comment.isResolved ? "checkmark.bubble" : "text.bubble")
        .font(.caption)
        .foregroundStyle(comment.isResolved ? .secondary : WorkspaceChrome.selection)
      Text(verbatim: comment.body)
        .font(.caption)
        .foregroundStyle(comment.isResolved ? .secondary : .primary)
        .strikethrough(comment.isResolved)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 420, alignment: .leading)
        .textSelection(.enabled)
      Spacer(minLength: 4)
      Button(comment.isResolved ? "Reopen" : "Resolve") {
        context.onResolve(comment.id, !comment.isResolved)
      }
      .buttonStyle(.borderless)
      .font(.caption2)
      .accessibilityIdentifier("inspector.diff.comment.resolve")
      Button {
        context.onDelete(comment.id)
      } label: {
        Image(systemName: "trash").font(.caption2)
      }
      .buttonStyle(.borderless)
      .help("Delete Comment")
      .accessibilityLabel("Delete Comment")
      .accessibilityIdentifier("inspector.diff.comment.delete")
    }
    .padding(8)
    .background(
      (context.colorScheme == .light ? Color.black : Color.white).opacity(0.06),
      in: RoundedRectangle(cornerRadius: 7, style: .continuous)
    )
    .overlay(
      RoundedRectangle(cornerRadius: 7, style: .continuous)
        .stroke(WorkspaceChrome.selection.opacity(comment.isResolved ? 0.12 : 0.35))
    )
    .opacity(comment.isResolved ? 0.7 : 1)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(verbatim: "Review comment\(comment.isResolved ? ", resolved" : ""): \(comment.body)"))
  }
}
