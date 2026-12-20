import SwiftUI

/// Side-by-side diff: old lines on the left, new lines on the right, removed/added runs paired by
/// `SplitDiffPairing`. Lines wrap inside each half so the narrow inspector needs no horizontal scrolling.
struct SplitDiffPane: View {
  let rows: [SplitDiffRow]
  let context: DiffRowContext

  var body: some View {
    LazyVStack(alignment: .leading, spacing: 0) {
      ForEach(rows) { row in
        VStack(alignment: .leading, spacing: 0) {
          if let header = row.header {
            DiffHeaderRow(line: header, context: context)
          } else {
            HStack(alignment: .top, spacing: 0) {
              cell(row.left, old: true)
              Rectangle()
                .fill(.separator)
                .frame(width: 1)
              cell(row.right, old: false)
            }
            .fixedSize(horizontal: false, vertical: true)
          }
          DiffPinnedCommentsView(comments: pinned(row), context: context)
        }
        .id(row.id)
      }
    }
    .accessibilityIdentifier("inspector.changes.diff.split")
  }

  @ViewBuilder
  private func cell(_ line: WorktreeDiffLine?, old: Bool) -> some View {
    if let line {
      DiffCodeLineRow(line: line, context: context, showsOldNumber: old, showsNewNumber: !old, wraps: true)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    } else {
      DiffEmptyCell(colorScheme: context.colorScheme)
        .frame(maxHeight: .infinity)
    }
  }

  /// Comments for both halves of the row; a context line is the same line on both sides, so it counts once.
  private func pinned(_ row: SplitDiffRow) -> [InspectorDiffComment] {
    let left = row.left.map(context.pinned) ?? []
    guard row.right?.id != row.left?.id else { return left }
    return left + (row.right.map(context.pinned) ?? [])
  }
}

/// Header for the selected file: status, path, Viewed toggle, layout switch, hunk/find navigation and
/// the explicit Stage / Unstage / Discard actions (Working Tree scope only).
struct DiffFileHeader: View {
  let file: WorktreeDiffFile
  let colorScheme: ColorScheme
  let reduceTransparency: Bool
  let isReviewed: Bool
  @Binding var layout: DiffLayoutMode
  let fileActions: [WorktreeFileAction]
  let actionInFlight: Bool
  let onToggleReviewed: () -> Void
  let onHunk: (_ forward: Bool) -> Void
  let onFind: () -> Void
  let onFileAction: (WorktreeFileAction) -> Void
  let onCommentFile: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 6) {
        Text(verbatim: file.status.rawValue)
          .font(.caption2.weight(.bold).monospaced())
          .foregroundStyle(DiffInspectorPalette.statusColor(file.status, colorScheme: colorScheme))
        Text(verbatim: file.displayPath)
          .font(.caption.weight(.semibold).monospaced())
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer(minLength: 4)
        Toggle(isOn: Binding(get: { isReviewed }, set: { _ in onToggleReviewed() })) {
          Text("Viewed").font(.caption)
        }
        .toggleStyle(.checkbox)
        .help("Mark File Reviewed (M)")
        .accessibilityIdentifier("inspector.diff.reviewed")
      }
      HStack(spacing: 8) {
        Picker("Diff Layout", selection: $layout) {
          ForEach(DiffLayoutMode.allCases) { mode in
            Text(mode.title).tag(mode)
          }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
        .accessibilityIdentifier("inspector.diff.layout")
        Spacer(minLength: 4)
        iconButton("chevron.up", help: "Previous Hunk ([)") { onHunk(false) }
        iconButton("chevron.down", help: "Next Hunk (])") { onHunk(true) }
        iconButton("magnifyingglass", help: "Find in Diff (⌘F)", action: onFind)
        iconButton("text.bubble", help: "Add Review Comment on File", action: onCommentFile)
        if !fileActions.isEmpty {
          fileActionsMenu
        }
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 6)
    .background(DiffInspectorPalette.chromeBarBackground(
      colorScheme: colorScheme,
      reduceTransparency: reduceTransparency
    ))
  }

  private var fileActionsMenu: some View {
    Menu {
      ForEach(fileActions, id: \.self) { action in
        Button(role: action == .discard ? .destructive : nil) {
          onFileAction(action)
        } label: {
          Label(action.title, systemImage: action.systemImage)
        }
      }
    } label: {
      if actionInFlight {
        ProgressView().controlSize(.mini)
      } else {
        Image(systemName: "ellipsis.circle")
      }
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    .disabled(actionInFlight)
    .help("Stage, Unstage or Discard This File")
    .accessibilityLabel("File Actions")
    .accessibilityIdentifier("inspector.diff.fileActions")
  }

  private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.caption)
    }
    .buttonStyle(.borderless)
    .help(help)
    .accessibilityLabel(help)
  }
}

/// Inline `⌘F` find bar: Return goes to the next match, the chevrons step, Escape closes.
struct DiffFindBar: View {
  @Binding var query: String
  let matchCount: Int
  let currentIndex: Int?
  let isFocused: FocusState<Bool>.Binding
  let onStep: (_ forward: Bool) -> Void
  let onClose: () -> Void

  private var counter: String {
    guard !query.isEmpty else { return "" }
    guard matchCount > 0 else { return "No matches" }
    return "\((currentIndex ?? 0) + 1) of \(matchCount)"
  }

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(.secondary)
      TextField("Find in Diff", text: $query)
        .textFieldStyle(.plain)
        .font(.callout)
        .focused(isFocused)
        .onSubmit { onStep(true) }
        .onKeyPress(.escape) {
          onClose()
          return .handled
        }
        .accessibilityIdentifier("inspector.diff.find.field")
      Text(verbatim: counter)
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("inspector.diff.find.count")
      Button { onStep(false) } label: { Image(systemName: "chevron.up") }
        .buttonStyle(.borderless)
        .disabled(matchCount == 0)
        .accessibilityLabel("Previous Match")
      Button { onStep(true) } label: { Image(systemName: "chevron.down") }
        .buttonStyle(.borderless)
        .disabled(matchCount == 0)
        .accessibilityLabel("Next Match")
      Button(action: onClose) { Image(systemName: "xmark.circle.fill") }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .accessibilityLabel("Close Find")
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 5)
  }
}
