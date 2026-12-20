import SwiftUI
import TamokClient
import TamokProtocol

/// One changed file's diff against HEAD (TAM-23), read-only: old and new line numbers in a narrow gutter, added
/// and removed lines tinted, cheap syntax highlighting, and lines that wrap so nothing hides off the side of a
/// phone. The host caps the diff; a note says when it did. A tap on a line opens `DiffCommentSheet`; saved comments
/// show under their lines and in the review bar, which adds them to the composer draft only on a tap (TAM-247).
struct FileDiffView: View {
  /// The line tints, light enough that every syntax colour keeps AA on them (`DiffHighlighterTests`); a solid
  /// edge in the same colour marks the line.
  static let addedTint = 0.06
  static let removedTint = 0.05

  let route: DiffRoute
  let store: HostStore
  let client: (any HostClient)?
  /// The open session whose review tray and composer the comments use; looked up when not passed.
  var detail: SessionDetailModel?
  @State private var errorMessage: String?
  @State private var finished = false
  @State private var commentTarget: DiffLineTarget?

  private var session: SessionDetailModel? {
    detail ?? SessionDetailModel.activeDetail(sessionId: route.sessionId, store: store)
  }

  var body: some View {
    let diff = store.diff(sessionId: route.sessionId, path: route.path)
    let session = session
    let tray = session?.changes.reviewTray
    FileDiffContent(
      path: route.path,
      file: store.changes(for: route.sessionId)?.files.first { $0.path == route.path },
      diff: diff,
      finished: finished,
      errorMessage: errorMessage,
      tray: tray,
      onSelectLine: tray == nil ? nil : { line in
        let maxLine = diff.flatMap { DiffLineTarget.maxLineNumber(in: $0.lines) }
        commentTarget = DiffLineTarget(path: route.path, line: line, maxLine: maxLine)
      }
    )
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if let tray {
        DiffReviewDock(tray: tray, detail: session)
      }
    }
    .navigationTitle((route.path as NSString).lastPathComponent)
    .navigationBarTitleDisplayMode(.inline)
    .task { await load() }
    .sheet(item: $commentTarget) { target in
      if let tray {
        DiffCommentSheet(target: target, tray: tray)
      }
    }
  }

  /// Wide enough for the largest line number, in mono digits of `digitWidth` points (7.5 at the default
  /// Dynamic Type size; `DiffLines` scales it).
  static func gutterWidth(_ lines: [DiffLine], digitWidth: CGFloat = 7.5) -> CGFloat {
    let largest = lines.map { max($0.oldLine ?? 0, $0.newLine ?? 0) }.max() ?? 0
    return CGFloat(max(2, String(largest).count)) * digitWidth
  }

  private func load() async {
    guard let client else {
      errorMessage = ConnectionError.notConnected.message
      finished = true
      return
    }
    do {
      try await client.readDiff(sessionId: route.sessionId, path: route.path)
    } catch {
      errorMessage = error.message
    }
    finished = true
  }
}

/// The diff screen without its loading: the file's header, then its lines or what stands in for them.
/// Snapshot-tested in light and dark at three Dynamic Type sizes (`DiffSnapshotTests`, TAM-54).
struct FileDiffContent: View {
  let path: String
  let file: ChangedFile?
  let diff: FileDiff?
  var finished = true
  var errorMessage: String?
  /// The session's review comments, drawn under their lines; nil draws the diff without comments.
  var tray: DiffReviewTray?
  var onSelectLine: ((DiffLine) -> Void)?

  var body: some View {
    VStack(spacing: 0) {
      header
      Palette.hairline.frame(height: 1)
      content
        .frame(maxHeight: .infinity)
    }
    .background { SessionBackground() }
    .accessibilityIdentifier("diff-view")
  }

  private var header: some View {
    HStack(spacing: 6) {
      if let file {
        Text(verbatim: ChangesStyle.label(file.status))
          .foregroundStyle(ChangesStyle.color(file.status))
      }
      Text(verbatim: path)
        .font(.mono(.caption))
        .foregroundStyle(Palette.inkSecondary)
        .lineLimit(1)
        .truncationMode(.head)
        .accessibilityIdentifier("diff-path")
      Spacer(minLength: 4)
      if let file {
        Text(verbatim: ChangesStyle.counts(file))
          .font(.mono(.caption, weight: .medium))
          .foregroundStyle(Palette.inkSecondary)
      }
    }
    .font(.hanken(.footnote, weight: .semibold))
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
  }

  @ViewBuilder private var content: some View {
    if let diff {
      if diff.binary {
        EmptyStateView(title: "Binary file", symbol: "doc", message: "Tamok shows text diffs only.")
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            DiffLines(lines: diff.lines, path: diff.path, tray: tray, onSelectLine: onSelectLine)
            if diff.truncated {
              DiffTruncatedNote()
            }
          }
          .padding(.vertical, 6)
        }
        .accessibilityIdentifier("diff-lines")
      }
    } else if !finished {
      ProgressView("Reading the diff…")
        .font(.hanken(.callout))
    } else {
      EmptyStateView(title: "No diff", symbol: "doc.text.magnifyingglass", message: errorMessage ?? "Nothing to show.")
        .accessibilityIdentifier("diff-unavailable")
    }
  }
}

/// One file's diff lines with a shared gutter and the file's highlighter. The file diff and each file of the
/// Whole PR view (TAM-54) draw them the same way. A line with a review comment has its card right below it.
struct DiffLines: View {
  let lines: [DiffLine]
  let path: String
  var tray: DiffReviewTray?
  var onSelectLine: ((DiffLine) -> Void)?
  /// The line numbers' digits grow with Dynamic Type, so large sizes do not cut them off.
  @ScaledMetric(relativeTo: .caption2) private var digitWidth = 7.5

  var body: some View {
    let highlighter = DiffHighlighter(path: path)
    let gutter = FileDiffView.gutterWidth(lines, digitWidth: digitWidth)
    let comments = tray?.commentsByAnchor(path: path) ?? [:]
    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
      let comment = comments.isEmpty ? nil : DiffCommentAnchor(path: path, line: line).flatMap { comments[$0] }
      DiffLineRow(
        line: line, highlighter: highlighter, gutter: gutter, hasComment: comment != nil, onSelectLine: onSelectLine
      )
      if let comment, let tray {
        DiffInlineCommentCard(
          comment: comment,
          edit: { onSelectLine?(line) },
          delete: { tray.remove(id: comment.id) }
        )
      }
    }
  }
}

/// Shown under a diff the host cut.
struct DiffTruncatedNote: View {
  var body: some View {
    Text("The diff is longer than Tamok shows on a phone. Read the rest on the Mac.")
      .font(.hanken(.footnote, weight: .medium))
      .foregroundStyle(Palette.inkSecondary)
      .padding(16)
      .accessibilityIdentifier("diff-truncated")
  }
}

private struct DiffLineRow: View {
  let line: DiffLine
  let highlighter: DiffHighlighter?
  let gutter: CGFloat
  var hasComment = false
  var onSelectLine: ((DiffLine) -> Void)?

  var body: some View {
    switch line.kind {
    case .hunk, .meta, .unknown:
      Text(verbatim: line.text)
        .font(.mono(.caption2, weight: line.kind == .hunk ? .semibold : .regular))
        .foregroundStyle(Palette.inkSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, line.kind == .hunk ? 6 : 1)
        .background(line.kind == .hunk ? Palette.card : .clear)
    case .context, .added, .removed:
      codeRow
    }
  }

  @ViewBuilder private var codeRow: some View {
    let row = HStack(alignment: .firstTextBaseline, spacing: 6) {
      number(line.oldLine)
      number(line.newLine)
      Text(verbatim: marker)
        .foregroundStyle(markerColor)
        .accessibilityHidden(true)
      Text(highlighter?.attributed(line.text) ?? AttributedString(line.text))
        .foregroundStyle(Palette.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
    .font(.mono(.caption))
    .padding(.horizontal, 8)
    .padding(.vertical, 1)
    .background(background)
    .background(Palette.page)
    .overlay(alignment: .leading) {
      if line.kind != .context {
        markerColor.frame(width: 3)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: "\(accessibilityKind) \(line.text)"))

    if let onSelectLine, line.newLine != nil || line.oldLine != nil {
      row
        .contentShape(Rectangle())
        .onTapGesture { onSelectLine(line) }
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(hasComment ? "Edits its review comment" : "Adds a review comment")
    } else {
      row
    }
  }

  private func number(_ value: Int?) -> some View {
    Text(verbatim: value.map(String.init) ?? "")
      .font(.mono(.caption2))
      .foregroundStyle(Palette.inkTertiary)
      .monospacedDigit()
      .frame(width: gutter, alignment: .trailing)
      .accessibilityHidden(true)
  }

  private var marker: String {
    switch line.kind {
    case .added: "+"
    case .removed: "−"
    default: " "
    }
  }

  private var markerColor: Color {
    line.kind == .added ? Palette.working : Palette.failed
  }

  private var background: Color {
    switch line.kind {
    case .added: Palette.working.opacity(FileDiffView.addedTint)
    case .removed: Palette.failed.opacity(FileDiffView.removedTint)
    default: .clear
    }
  }

  private var accessibilityKind: String {
    switch line.kind {
    case .added: "Added:"
    case .removed: "Removed:"
    default: ""
    }
  }
}
