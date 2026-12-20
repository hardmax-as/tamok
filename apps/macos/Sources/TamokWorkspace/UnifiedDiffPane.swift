import AppKit
import SwiftUI

/// Renders one selected file's diff (unified or side-by-side) with syntax highlighting, `⌘F` find,
/// `]` / `[` hunk navigation, `m` to mark the file reviewed, inline pinned review comments and
/// binary/symlink/empty states. Every mutating action is an explicit click.
struct UnifiedDiffPane: View {
  let file: WorktreeDiffFile
  let content: WorktreeFileDiffContent
  let colorScheme: ColorScheme
  let reduceTransparency: Bool
  let store: WorktreeDiffStore
  let tray: InspectorDiffCommentTray
  let onSelectLine: (InspectorCommentTarget) -> Void
  let onFileAction: (WorktreeFileAction) -> Void

  @State private var findVisible = false
  @State private var query = ""
  @State private var matchIndex: Int?
  @State private var currentLineID: Int?
  @State private var scrollTarget: Int?
  @State private var commandFMonitor: Any?
  @FocusState private var paneFocused: Bool
  @FocusState private var findFocused: Bool

  private var parsed: WorktreeParsedDiff? {
    if case let .unified(parsed) = content {
      return parsed
    }
    return nil
  }

  private var matches: [Int] {
    guard findVisible, let parsed else { return [] }
    return DiffFind.matches(query, in: parsed.lines)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      DiffFileHeader(
        file: file,
        colorScheme: colorScheme,
        reduceTransparency: reduceTransparency,
        isReviewed: store.isReviewed(file),
        layout: Binding(get: { store.layoutMode }, set: { store.layoutMode = $0 }),
        fileActions: store.scope == .workingTree ? WorktreeDiffFileActions.available(for: file) : [],
        actionInFlight: store.fileActionPath == file.path,
        onToggleReviewed: { store.toggleReviewed(file) },
        onHunk: { jumpToHunk(forward: $0) },
        onFind: showFind,
        onFileAction: onFileAction,
        onCommentFile: { onSelectLine(InspectorCommentTarget(path: file.displayPath, line: nil, snippet: nil)) }
      )
      if findVisible {
        DiffFindBar(
          query: $query,
          matchCount: matches.count,
          currentIndex: matchIndex,
          isFocused: $findFocused,
          onStep: { stepMatch(forward: $0) },
          onClose: closeFind
        )
      }
      Divider()
      DiffContentBody(content: content) { parsed in
        diffScrollView(parsed)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .focusable()
    .focused($paneFocused)
    .focusEffectDisabled()
    .onKeyPress(characters: CharacterSet(charactersIn: "[]mM"), phases: .down) { press in
      handleKey(press.characters)
    }
    .onChange(of: paneFocused || findFocused) { _, active in
      active ? installCommandF() : removeCommandF()
    }
    .onChange(of: file.path) { _, _ in
      currentLineID = nil
      matchIndex = nil
    }
    .onChange(of: query) { _, _ in
      matchIndex = nil
    }
    .onDisappear(perform: removeCommandF)
    .accessibilityIdentifier("inspector.changes.diff")
  }

  private func diffScrollView(_ parsed: WorktreeParsedDiff) -> some View {
    let context = rowContext()
    let split = store.layoutMode == .split
    return ScrollViewReader { proxy in
      ScrollView(split ? [.vertical] : [.vertical, .horizontal]) {
        VStack(alignment: .leading, spacing: 0) {
          if split {
            SplitDiffPane(rows: SplitDiffPairing.rows(parsed.lines), context: context)
          } else {
            unifiedRows(parsed, context: context)
          }
          if let notice = parsed.truncationNotice {
            Text(verbatim: notice)
              .font(.caption2)
              .foregroundStyle(.secondary)
              .padding(.horizontal, 10)
              .padding(.vertical, 8)
          }
        }
        .frame(minWidth: split ? nil : 360, alignment: .leading)
        .padding(.vertical, 4)
        .simultaneousGesture(TapGesture().onEnded { paneFocused = true })
      }
      .background(DiffInspectorPalette.codeSurface(colorScheme: colorScheme, reduceTransparency: reduceTransparency))
      .onChange(of: scrollTarget) { _, target in
        guard let target else { return }
        let rowID = split ? Self.splitRowID(containing: target, in: parsed.lines) : target
        withAnimation(.easeOut(duration: 0.15)) {
          proxy.scrollTo(rowID, anchor: .center)
        }
        scrollTarget = nil
      }
    }
  }

  private func unifiedRows(_ parsed: WorktreeParsedDiff, context: DiffRowContext) -> some View {
    LazyVStack(alignment: .leading, spacing: 0) {
      ForEach(parsed.lines) { line in
        VStack(alignment: .leading, spacing: 0) {
          if line.kind == .hunk || line.kind == .meta {
            DiffHeaderRow(line: line, context: context)
          } else {
            DiffCodeLineRow(line: line, context: context)
          }
          DiffPinnedCommentsView(comments: context.pinned(line), context: context)
        }
        .id(line.id)
      }
    }
  }

  private func rowContext() -> DiffRowContext {
    let found = matches
    return DiffRowContext(
      path: file.displayPath,
      highlighter: MacDiffHighlighter(path: file.path),
      colorScheme: colorScheme,
      reduceTransparency: reduceTransparency,
      matches: Set(found),
      currentMatch: matchIndex.flatMap { found.indices.contains($0) ? found[$0] : nil },
      pins: DiffRowContext.pins(for: file.displayPath, in: tray.comments),
      onSelectLine: { target in
        paneFocused = true
        onSelectLine(target)
      },
      onResolve: { tray.setResolved(id: $0, $1) },
      onDelete: { tray.remove(id: $0) }
    )
  }

  /// Row ID in split mode for a line, since paired rows take the ID of their left (old) line.
  static func splitRowID(containing lineID: Int, in lines: [WorktreeDiffLine]) -> Int {
    SplitDiffPairing.rows(lines).first { $0.lineIDs.contains(lineID) }?.id ?? lineID
  }

  private func handleKey(_ characters: String) -> KeyPress.Result {
    guard !findFocused else { return .ignored }
    switch characters {
    case "]": jumpToHunk(forward: true)
    case "[": jumpToHunk(forward: false)
    case "m", "M": store.toggleReviewed(file)
    default: return .ignored
    }
    return .handled
  }

  private func jumpToHunk(forward: Bool) {
    paneFocused = true
    guard let parsed else { return }
    let hunks = DiffHunkNavigation.hunkIDs(parsed.lines)
    guard let target = DiffHunkNavigation.target(from: currentLineID, hunks: hunks, forward: forward) else { return }
    currentLineID = target
    scrollTarget = target
  }

  private func showFind() {
    findVisible = true
    findFocused = true
  }

  private func closeFind() {
    findVisible = false
    matchIndex = nil
    paneFocused = true
  }

  private func stepMatch(forward: Bool) {
    let found = matches
    guard let next = DiffFind.step(from: matchIndex, count: found.count, forward: forward) else { return }
    matchIndex = next
    currentLineID = found[next]
    scrollTarget = found[next]
  }

  /// `⌘F` opens this find bar only while the diff pane (or its find field) has focus, so it never
  /// takes the shortcut from the terminal's own find.
  private func installCommandF() {
    guard commandFMonitor == nil else { return }
    commandFMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
      guard flags == .command, event.charactersIgnoringModifiers?.lowercased() == "f" else { return event }
      showFind()
      return nil
    }
  }

  private func removeCommandF() {
    if let commandFMonitor {
      NSEvent.removeMonitor(commandFMonitor)
      self.commandFMonitor = nil
    }
  }
}

/// Loading, binary, symlink, empty and refused states, or the parsed diff via `unified`.
private struct DiffContentBody<Diff: View>: View {
  let content: WorktreeFileDiffContent
  @ViewBuilder let unified: (WorktreeParsedDiff) -> Diff

  var body: some View {
    switch content {
    case .loading:
      ProgressView().controlSize(.small)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    case let .binary(size):
      statusCard(
        symbol: "doc.zipper",
        title: "Binary File",
        detail: size.map { "Binary diff not shown (\(WorkspaceLocale.fileBytes($0)))." } ?? "Binary diff not shown."
      )
    case let .symlink(target, oldTarget, escapesRoot):
      symlinkCard(target: target, oldTarget: oldTarget, escapesRoot: escapesRoot)
    case .empty:
      statusCard(symbol: "doc.text", title: "No Textual Diff", detail: "No textual changes to display for this file.")
    case let .refused(reason):
      statusCard(symbol: "exclamationmark.triangle", title: "Diff Unavailable", detail: reason)
    case let .unified(parsed):
      unified(parsed)
    }
  }

  private func symlinkCard(target: String, oldTarget: String?, escapesRoot: Bool) -> some View {
    VStack(spacing: 8) {
      Image(systemName: escapesRoot ? "exclamationmark.triangle" : "link")
        .font(.title3)
        .foregroundStyle(escapesRoot ? .orange : .secondary)
      Text("Symbolic Link").font(.subheadline.weight(.semibold))
      let label = if let oldTarget, !oldTarget.isEmpty, oldTarget != target {
        "\(oldTarget) → \(target)"
      } else {
        "→ \(target)"
      }
      Text(verbatim: label)
        .font(.caption.monospaced())
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
      if escapesRoot {
        Text("Target points outside the worktree; contents are not followed.")
          .font(.caption2)
          .foregroundStyle(.orange)
          .multilineTextAlignment(.center)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(16)
  }

  private func statusCard(symbol: String, title: String, detail: String) -> some View {
    VStack(spacing: 6) {
      Image(systemName: symbol).font(.title3).foregroundStyle(.secondary)
      Text(title).font(.subheadline.weight(.semibold))
      Text(verbatim: detail)
        .font(.caption)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(16)
  }
}
