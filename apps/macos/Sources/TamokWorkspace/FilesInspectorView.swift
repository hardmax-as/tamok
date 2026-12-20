import AppKit
import SwiftUI

/// Right-side Files Inspector panel (TAM-240): lazy worktree directory tree with git status badges,
/// gitignored dimming, symlink-escape protection, read-only preview, and Reveal/Open in Editor actions.
struct FilesInspectorView: View {
  let workspace: Workspace
  let close: () -> Void
  @State private var commentTarget: InspectorCommentTarget?

  private var tree: WorktreeFileTree {
    workspace.inspector.fileTree
  }

  private var reviewTray: InspectorDiffCommentTray {
    workspace.inspector.reviewTray
  }

  var body: some View {
    let context = workspace.selectedWorktreeContext
    VStack(alignment: .leading, spacing: 0) {
      header(context: context)
      Divider()
      if let folder = context?.folder {
        worktreeBanner(folder: folder, branch: context?.branch)
        Divider()
        fileList(root: folder)
        if let selected = tree.selectedPath, let preview = tree.preview {
          Divider()
          FilePreviewPane(
            relativePath: selected,
            root: folder,
            hasGitChanges: tree.gitStatus.badge(for: selected, isDirectory: false) != nil,
            preview: preview,
            workspace: workspace,
            close: tree.closePreview,
            onSelectLine: { commentTarget = $0 }
          )
        }
        InspectorReviewTrayView(workspace: workspace, tray: reviewTray)
      } else {
        emptyState
      }
    }
    .task(id: context?.folder) {
      await tree.load(root: context?.folder)
    }
    .sheet(item: $commentTarget) { target in
      InspectorCommentComposerSheet(
        target: target,
        onStage: { comment in
          reviewTray.add(comment)
          commentTarget = nil
        },
        onCancel: { commentTarget = nil }
      )
    }
  }

  private func header(context: SelectedWorktreeContext?) -> some View {
    HStack(spacing: 8) {
      Label("Files", systemImage: "folder").font(.headline)
      Spacer()
      if let folder = context?.folder {
        Button {
          Task { await tree.load(root: folder, force: true) }
        } label: {
          Image(systemName: "arrow.clockwise")
        }
        .buttonStyle(.borderless)
        .help("Refresh Files")
        .accessibilityLabel("Refresh Files")
        .accessibilityIdentifier("inspector.files.refresh")
      }
      Button(action: close) {
        Image(systemName: "xmark")
      }
      .buttonStyle(.borderless)
      .help("Hide Inspector")
      .accessibilityLabel("Hide Inspector")
      .accessibilityIdentifier("inspector.close")
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
  }

  private func worktreeBanner(folder: String, branch: String?) -> some View {
    HStack(spacing: 6) {
      Text(verbatim: URL(fileURLWithPath: folder).lastPathComponent)
        .font(.caption.weight(.semibold))
        .lineLimit(1)
        .truncationMode(.middle)
      if let branch {
        Text(verbatim: branch)
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
      Spacer()
      if tree.loading {
        ProgressView().controlSize(.mini)
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 7)
  }

  private func fileList(root: String) -> some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 1) {
        ForEach(tree.visibleRows) { row in
          switch row.kind {
          case let .entry(entry):
            entryRow(entry, depth: row.depth, root: root)
          case let .truncated(_, remaining):
            Text(verbatim: "… \(remaining) more items not shown")
              .font(.caption)
              .foregroundStyle(.tertiary)
              .padding(.leading, CGFloat(row.depth) * 14 + 28)
              .padding(.vertical, 4)
          }
        }
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
    }
    .accessibilityIdentifier("inspector.files.list")
  }

  private func entryRow(_ entry: WorktreeFileEntry, depth: Int, root: String) -> some View {
    let badge = tree.gitStatus.badge(for: entry.relativePath, isDirectory: entry.isDirectory)
    let ignored = tree.gitStatus.isIgnored(entry.relativePath)
    let selected = tree.selectedPath == entry.relativePath
    let isExpanded = tree.expanded.contains(entry.relativePath)
    return HStack(spacing: 5) {
      if entry.canExpand {
        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
          .font(.caption2.weight(.semibold))
          .foregroundStyle(.secondary)
          .frame(width: 12)
      } else {
        Color.clear.frame(width: 12, height: 1)
      }
      Image(systemName: iconName(for: entry, expanded: isExpanded))
        .font(.callout)
        .foregroundStyle(entry.escapesRoot ? .orange : (entry.isDirectory ? .secondary : .primary))
        .frame(width: 16)
      Text(verbatim: entry.name)
        .font(.callout)
        .strikethrough(entry.isDeleted)
        .lineLimit(1)
        .truncationMode(.middle)
      Spacer(minLength: 4)
      if let badge {
        FileRowBadgeView(
          entry: entry,
          badge: badge,
          onViewDiff: { workspace.inspector.openDiff(for: entry.relativePath) }
        )
      }
    }
    .opacity(ignored ? 0.45 : (entry.isDeleted ? 0.65 : 1))
    .padding(.leading, CGFloat(depth) * 14 + 6)
    .padding(.trailing, 8)
    .padding(.vertical, 4)
    .background(selected ? WorkspaceChrome.selection.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
    .contentShape(Rectangle())
    .onTapGesture(count: 2) { handleDoubleTap(entry, root: root) }
    .onTapGesture(count: 1) { handleSingleTap(entry) }
    .contextMenu { entryMenu(entry, root: root) }
  }

  private func handleSingleTap(_ entry: WorktreeFileEntry) {
    if entry.canExpand {
      Task { await tree.toggleExpanded(entry) }
    } else if entry.canPreview {
      tree.select(entry.relativePath)
    }
  }

  private func handleDoubleTap(_ entry: WorktreeFileEntry, root: String) {
    if entry.canExpand {
      Task { await tree.toggleExpanded(entry) }
    } else if entry.canPreview {
      Task { await tree.openPreview(relativePath: entry.relativePath) }
    } else if !entry.escapesRoot, !entry.isDeleted,
              let resolved = WorktreeDirectoryReader.strictRealpath(root),
              let full = WorktreeDirectoryReader.containedPath(relativePath: entry.relativePath, resolvedRoot: resolved)
    {
      NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: full)])
    }
  }

  @ViewBuilder
  private func entryMenu(_ entry: WorktreeFileEntry, root: String) -> some View {
    if !entry.isDirectory, tree.gitStatus.badge(for: entry.relativePath, isDirectory: false) != nil {
      Button("View Diff", systemImage: "plus.forwardslash.minus") {
        workspace.inspector.openDiff(for: entry.relativePath)
      }
    }
    if entry.canPreview {
      Button("Quick Preview", systemImage: "eye") {
        Task { await tree.openPreview(relativePath: entry.relativePath) }
      }
      Button("Add Review Comment…", systemImage: "text.bubble") {
        commentTarget = InspectorCommentTarget(path: entry.relativePath, line: nil, snippet: nil)
      }
    }
    if !entry.escapesRoot, !entry.isDeleted,
       let resolved = WorktreeDirectoryReader.strictRealpath(root),
       let full = WorktreeDirectoryReader.containedPath(relativePath: entry.relativePath, resolvedRoot: resolved)
    {
      Button("Reveal in Finder", systemImage: "finder") {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: full)])
      }
      if let app = workspace.preferredOpenInApp, app.id != "finder" {
        Button("Open in \(app.name)", systemImage: "arrow.up.forward.app") {
          app.openFile(full, defaults: workspace.defaults) {
            workspace.newTerminal(in: resolved, script: OpenInApp.editorScript)
          }
        }
      }
    }
  }

  private func iconName(for entry: WorktreeFileEntry, expanded: Bool) -> String {
    if entry.escapesRoot {
      return "exclamationmark.triangle"
    }
    if entry.isDirectory {
      return expanded ? "folder.fill" : "folder"
    }
    if entry.isSymlink {
      return "link"
    }
    return "doc.text"
  }

  private var emptyState: some View {
    VStack(spacing: 8) {
      Image(systemName: "folder").font(.title2).foregroundStyle(.secondary)
      Text("No Folder Selected").font(.subheadline.weight(.semibold))
      Text("Select a local worktree or folder in the sidebar to browse its files.")
        .font(.callout)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(20)
  }
}

private struct FileRowBadgeView: View {
  let entry: WorktreeFileEntry
  let badge: FileGitBadge
  let onViewDiff: () -> Void

  var body: some View {
    HStack(spacing: 4) {
      if !entry.isDirectory {
        Button(action: onViewDiff) {
          Image(systemName: "plus.forwardslash.minus")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .help("View Diff")
        .accessibilityLabel("View Diff for \(entry.name)")
        .accessibilityIdentifier("inspector.files.viewDiff.\(entry.relativePath)")
      }
      Text(verbatim: badge.rawValue)
        .font(.caption2.weight(.bold).monospaced())
        .foregroundStyle(badgeColor)
        .accessibilityLabel(badge.accessibilityName)
    }
  }

  private var badgeColor: Color {
    switch badge {
    case .added: .green
    case .modified: .yellow
    case .deleted: .red
    }
  }
}

private struct FilePreviewPane: View {
  let relativePath: String
  let root: String
  let hasGitChanges: Bool
  let preview: WorktreeFilePreview
  let workspace: Workspace
  let close: () -> Void
  let onSelectLine: (InspectorCommentTarget) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 6) {
        Text(verbatim: URL(fileURLWithPath: relativePath).lastPathComponent)
          .font(.caption.weight(.semibold))
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer()
        fileActions
        Button(action: close) {
          Image(systemName: "xmark")
        }
        .buttonStyle(.borderless)
        .help("Close Preview")
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
      Divider()
      previewBody
    }
    .frame(height: 220)
    .background(.black.opacity(0.22))
    .accessibilityIdentifier("inspector.files.preview")
  }

  @ViewBuilder
  private var fileActions: some View {
    if hasGitChanges {
      Button {
        workspace.inspector.openDiff(for: relativePath)
      } label: {
        Image(systemName: "plus.forwardslash.minus")
      }
      .buttonStyle(.borderless)
      .help("View Diff")
      .accessibilityLabel("View Diff")
      .accessibilityIdentifier("inspector.files.preview.viewDiff")
    }
    if let resolved = WorktreeDirectoryReader.strictRealpath(root),
       let full = WorktreeDirectoryReader.containedPath(relativePath: relativePath, resolvedRoot: resolved)
    {
      if let app = workspace.preferredOpenInApp, app.id != "finder" {
        Button {
          app.openFile(full, defaults: workspace.defaults) {
            workspace.newTerminal(in: resolved, script: OpenInApp.editorScript)
          }
        } label: {
          Image(systemName: "arrow.up.forward.app")
        }
        .buttonStyle(.borderless)
        .help("Open in \(app.name)")
      }
      Button {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: full)])
      } label: {
        Image(systemName: "folder")
      }
      .buttonStyle(.borderless)
      .help("Reveal in Finder")
    }
  }

  @ViewBuilder
  private var previewBody: some View {
    switch preview {
    case let .text(content, truncated, size):
      InspectorPreviewLinesView(
        relativePath: relativePath,
        content: content,
        truncated: truncated,
        size: size,
        onSelectLine: onSelectLine
      )
    case let .binary(size):
      VStack(spacing: 6) {
        Image(systemName: "doc.zipper").foregroundStyle(.secondary)
        Text(verbatim: "Binary file (\(WorkspaceLocale.fileBytes(size)))")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    case let .refused(reason):
      Text(verbatim: reason)
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(12)
    }
  }
}
