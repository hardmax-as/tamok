import SwiftUI

/// Right-side Changes / Diff inspector panel: Working Tree & Branch scopes, bounded file list,
/// unified diff viewer across all backdrops, and explicit click-to-stage inline review comments.
struct DiffInspectorView: View {
  let workspace: Workspace
  let close: () -> Void
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @State private var commentTarget: InspectorCommentTarget?
  @State private var discardTarget: WorktreeDiffFile?

  private var store: WorktreeDiffStore {
    workspace.inspector.diffStore
  }

  private var reviewTray: InspectorDiffCommentTray {
    workspace.inspector.reviewTray
  }

  private func configuredBaseBranch(for context: SelectedWorktreeContext?) -> String? {
    guard let repo = context?.repository else { return nil }
    return workspace.local?.repositorySettings.resolved(for: repo).baseBranch
  }

  var body: some View {
    let context = workspace.selectedWorktreeContext
    let baseBranch = configuredBaseBranch(for: context)
    VStack(alignment: .leading, spacing: 0) {
      header(context: context, baseBranch: baseBranch)
      Divider()
      if let folder = context?.folder {
        worktreeBanner(folder: folder, branch: store.summary?.branch ?? context?.branch)
        scopePicker(baseBranch: baseBranch)
        Divider()
        content(baseBranch: baseBranch)
        if store.state != .notGitRepository {
          Divider()
          WorktreeGitActionsView(
            store: workspace.inspector.gitActions,
            folder: folder,
            baseBranch: baseBranch,
            onRefresh: {
              await store.refresh(configuredBaseBranch: baseBranch)
              await workspace.local?.refreshChanges()
            }
          )
        }
        InspectorReviewTrayView(workspace: workspace, tray: reviewTray)
      } else {
        emptyState(
          symbol: "plus.forwardslash.minus",
          title: "No Folder Selected",
          message: "Select a local Git worktree in the sidebar to inspect its changes."
        )
      }
    }
    .task(id: "\(context?.folder ?? "")-\(baseBranch ?? "")") {
      await store.load(root: context?.folder, configuredBaseBranch: baseBranch, force: true)
      await workspace.inspector.gitActions.load(root: context?.folder)
    }
    .alert(item: $discardTarget) { file in
      Alert(
        title: Text(verbatim: "Discard changes to \(file.displayPath)?"),
        message: Text(DiffInspectorView.discardMessage(file)),
        primaryButton: .destructive(Text("Discard")) {
          Task { await runFileAction(.discard, on: file) }
        },
        secondaryButton: .cancel()
      )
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

  private func header(context: SelectedWorktreeContext?, baseBranch: String?) -> some View {
    HStack(spacing: 8) {
      Label("Changes", systemImage: WorkspaceInspectorPanel.changes.systemImage)
        .font(.headline)
      Spacer()
      if context?.folder != nil {
        Button {
          Task { await store.refresh(configuredBaseBranch: baseBranch) }
        } label: {
          Image(systemName: "arrow.clockwise")
        }
        .buttonStyle(.borderless)
        .help("Refresh Changes")
        .accessibilityLabel("Refresh Changes")
        .accessibilityIdentifier("inspector.changes.refresh")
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
      Text(verbatim: WorktreeDiffScrubber.scrubSingleLine(URL(fileURLWithPath: folder).lastPathComponent, limit: 120))
        .font(.caption.weight(.semibold))
        .lineLimit(1)
        .truncationMode(.middle)
      if let branch, !branch.isEmpty {
        Text(verbatim: branch)
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
      if let baseRef = store.summary?.baseRef, store.scope == .branch {
        Image(systemName: "arrow.left")
          .font(.caption2)
          .foregroundStyle(.tertiary)
        Text(verbatim: baseRef)
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
      Spacer()
      if store.loading {
        ProgressView().controlSize(.mini)
      }
    }
    .padding(.horizontal, 14)
    .padding(.top, 7)
    .padding(.bottom, 4)
  }

  @ViewBuilder
  private func content(baseBranch: String?) -> some View {
    switch store.state {
    case .idle, .loading:
      VStack(spacing: 10) {
        ProgressView().controlSize(.small)
        Text("Loading changes…").font(.callout).foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    case .notGitRepository:
      emptyState(
        symbol: "folder",
        title: "Not a Git Repository",
        message: "This folder is not a Git worktree. Select a Git repository to inspect diffs."
      )
    case let .onDefaultBranch(branch):
      emptyState(
        symbol: "arrow.triangle.branch",
        title: "On Default Branch",
        message: "Currently on \(branch). Switch to a feature branch to view a branch diff."
      )
    case let .noBaseBranch(message):
      emptyState(symbol: "arrow.triangle.branch", title: "No Base Branch", message: message)
    case let .empty(_, baseRef):
      emptyState(
        symbol: "checkmark.circle",
        title: store.scope == .workingTree ? "Working Tree Clean" : "No Branch Changes",
        message: store.scope == .workingTree
          ? "No unstaged, staged, or untracked changes in this worktree."
          : "No committed differences against \(baseRef ?? "the base branch")."
      )
    case let .failed(message):
      VStack(spacing: 10) {
        emptyState(symbol: "exclamationmark.triangle", title: "Could Not Load Changes", message: message)
        Button("Try Again") {
          Task { await store.refresh(configuredBaseBranch: baseBranch) }
        }
        .buttonStyle(.bordered)
      }
      .padding(.bottom, 16)
    case let .loaded(summary):
      loadedSplit(summary: summary)
    }
  }

  private func loadedSplit(summary: WorktreeDiffSummary) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      DiffReviewProgressBar(reviewed: store.reviewedCount, total: summary.files.count)
      DiffFileListView(
        summary: summary,
        selectedPath: store.selectedPath,
        colorScheme: colorScheme,
        isReviewed: { store.isReviewed($0) },
        onSelect: { store.selectFile($0) }
      )
      .frame(minHeight: 72, maxHeight: 168)
      if let error = store.fileActionError {
        DiffActionErrorBanner(message: error) { store.dismissFileActionError() }
      }
      Divider()
      if let file = store.selectedFile, let diff = store.selectedDiff {
        UnifiedDiffPane(
          file: file,
          content: diff,
          colorScheme: colorScheme,
          reduceTransparency: reduceTransparency,
          store: store,
          tray: reviewTray,
          onSelectLine: { commentTarget = $0 },
          onFileAction: { action in
            if action == .discard {
              discardTarget = file
            } else {
              Task { await runFileAction(action, on: file) }
            }
          }
        )
      } else {
        emptyState(
          symbol: "doc.text",
          title: "Select a File",
          message: "Choose a changed file above to inspect its diff."
        )
      }
    }
  }

  private func emptyState(symbol: String, title: String, message: String) -> some View {
    VStack(spacing: 8) {
      Image(systemName: symbol).font(.title2).foregroundStyle(.secondary)
      Text(title).font(.subheadline.weight(.semibold))
      Text(verbatim: message)
        .font(.callout)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(20)
  }
}

extension DiffInspectorView {
  /// Runs one explicit per-file action, then refreshes the commit/push panel and sidebar change counts.
  private func runFileAction(_ action: WorktreeFileAction, on file: WorktreeDiffFile) async {
    await store.perform(action, on: file)
    await workspace.inspector.gitActions.load(root: workspace.selectedWorktreeContext?.folder)
    await workspace.local?.refreshChanges()
  }

  private func scopePicker(baseBranch: String?) -> some View {
    HStack(spacing: 4) {
      ForEach(WorktreeDiffScope.allCases) { scope in
        let active = store.scope == scope
        Button {
          Task { await store.setScope(scope, configuredBaseBranch: baseBranch) }
        } label: {
          Text(scope.title)
            .font(.caption.weight(active ? .semibold : .regular))
            .foregroundStyle(active ? .primary : .secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .background(
              active ? WorkspaceChrome.selection.opacity(colorScheme == .light ? 0.14 : 0.20) : Color.clear,
              in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(scope.title) Diff Scope")
        .accessibilityValue(active ? "Selected" : "Unselected")
        .accessibilityIdentifier("inspector.changes.scope.\(scope.rawValue)")
      }
    }
    .padding(3)
    .background(
      (colorScheme == .light ? Color.black : Color.white).opacity(reduceTransparency ? 0.08 : 0.06),
      in: RoundedRectangle(cornerRadius: 8, style: .continuous)
    )
    .padding(.horizontal, 12)
    .padding(.bottom, 8)
  }

  static func discardMessage(_ file: WorktreeDiffFile) -> String {
    switch file.status {
    case .untracked:
      "This untracked file is deleted from disk. This cannot be undone."
    case .added:
      "This new file is removed from the index and deleted from disk. This cannot be undone."
    default:
      "Staged and unstaged changes are reverted to the last commit. This cannot be undone."
    }
  }
}
