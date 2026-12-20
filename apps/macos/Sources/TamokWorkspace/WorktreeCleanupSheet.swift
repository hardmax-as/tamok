import AppKit
import SwiftUI
import TamokProtocol

/// On-demand Worktree Storage & Safe Cleanup overview sheet (`TAM-248`).
struct WorktreeCleanupSheet: View {
  let workspace: Workspace
  @Bindable var model: WorktreeCleanupModel
  let close: () -> Void

  init(workspace: Workspace, model: WorktreeCleanupModel = WorktreeCleanupModel(), close: @escaping () -> Void) {
    self.workspace = workspace
    self.model = model
    self.close = close
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      header
      if let error = model.errorMessage {
        HStack(spacing: 8) {
          Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
          Text(verbatim: error).font(.callout).fixedSize(horizontal: false, vertical: true)
          Spacer()
          Button("Dismiss") { model.errorMessage = nil }.buttonStyle(.borderless)
        }
        .padding(10)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityIdentifier("worktree.cleanup.error")
      }
      content
      Divider()
      HStack {
        Text("Main checkouts, running agents, and open terminals are always protected.")
          .font(.caption)
          .foregroundStyle(.secondary)
        Spacer()
        Button("Done", action: close)
          .keyboardShortcut(.defaultAction)
          .accessibilityIdentifier("worktree.cleanup.done")
      }
    }
    .padding(20)
    .frame(minWidth: 640, minHeight: 420)
    .task { await model.scan(workspace: workspace) }
    .onDisappear { model.cancelScan() }
    .sheet(item: $model.pendingDeletion) { item in
      WorktreeDeleteConfirmSheet(
        item: item,
        deleteLocalBranch: $model.deleteLocalBranch,
        onCancel: { model.cancelDelete() },
        onConfirm: {
          Task { await model.confirmDelete(item, allowDirty: false, in: workspace) }
        }
      )
    }
    .alert(
      "Worktree has unsaved changes",
      isPresented: Binding(
        get: { model.confirmingDirtyDeletion != nil },
        set: {
          if !$0 {
            model.confirmingDirtyDeletion = nil
          }
        }
      ),
      presenting: model.confirmingDirtyDeletion
    ) { item in
      Button("Cancel", role: .cancel) { model.cancelDelete() }
      Button("Delete Anyway", role: .destructive) {
        Task { await model.confirmDelete(item, allowDirty: true, in: workspace) }
      }
    } message: { item in
      if let count = item.dirtyFileCount {
        let files = count == 1 ? "1 uncommitted or untracked file" : "\(count) uncommitted or untracked files"
        Text("“\(item.displayName)” has \(files). Deleting it will permanently discard those changes.")
      } else {
        Text("Git status for “\(item.displayName)” could not be verified. Deleting it may discard unsaved changes.")
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("worktree.cleanup.sheet")
  }

  private var header: some View {
    HStack(alignment: .center, spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text("Worktree Storage & Cleanup").font(.title3.weight(.semibold))
        HStack(spacing: 6) {
          if model.isScanning {
            ProgressView().controlSize(.small)
          }
          Text(verbatim: model.statusSummary)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .accessibilityIdentifier("worktree.cleanup.summary")
      }
      Spacer()
      Picker("Sort", selection: $model.sortOrder) {
        ForEach(WorktreeCleanupModel.SortOrder.allCases) { order in
          Text(order.title).tag(order)
        }
      }
      .labelsHidden()
      .pickerStyle(.segmented)
      .frame(width: 210)
      Button("Refresh", systemImage: "arrow.clockwise") {
        model.startScan(workspace: workspace)
      }
      .accessibilityIdentifier("worktree.cleanup.refresh")
    }
  }

  @ViewBuilder private var content: some View {
    if model.isScanning, model.items.isEmpty {
      VStack(spacing: 10) {
        ProgressView()
        Text("Scanning local Git worktrees…").font(.callout).foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if model.sortedItems.isEmpty {
      ContentUnavailableView(
        "No Git Worktrees Found",
        systemImage: "arrow.triangle.branch",
        description: Text("Add a Git repository to inspect worktree disk usage and clean up finished branches.")
      )
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 8) {
          ForEach(model.sortedItems) { item in
            WorktreeCleanupRow(
              item: item,
              isMeasuring: model.isMeasuring(item),
              canDelete: model.canDelete(item),
              deletionBlockReason: model.deletionBlockReason(for: item),
              deleting: model.deletingID == item.id
            ) {
              model.requestDelete(item)
            }
          }
        }
      }
    }
  }
}

private struct WorktreeCleanupRow: View {
  let item: WorktreeStorageItem
  let isMeasuring: Bool
  let canDelete: Bool
  let deletionBlockReason: String?
  let deleting: Bool
  let onDelete: () -> Void

  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 6) {
          Text(verbatim: item.displayName).font(.body.weight(.medium)).lineLimit(1)
          Text(verbatim: item.repositoryName).font(.caption).foregroundStyle(.secondary)
          if item.isMainCheckout {
            badge("Main", tint: .secondary)
          }
          if let pr = item.pullRequest {
            badge(prLabel(pr), tint: pr.state == .merged ? .purple : .green)
          }
        }
        HStack(spacing: 10) {
          if isMeasuring {
            HStack(spacing: 4) {
              ProgressView().controlSize(.mini)
              Text("Measuring…")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          } else {
            Text(verbatim: item.formattedSize).font(.caption.monospacedDigit().weight(.semibold))
          }
          if let date = item.lastActivity {
            Text(date, style: .relative)
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          if !isMeasuring {
            if let count = item.dirtyFileCount, count > 0 {
              badge("\(count) uncommitted", tint: .orange)
            } else if item.dirtyStatusUnknown {
              badge("Status unknown", tint: .orange)
            }
          }
          if item.hasActiveAgent {
            badge("Agent running", tint: .red)
          } else if item.hasLiveTerminal {
            badge("Terminal open", tint: .orange)
          }
        }
      }
      Spacer()
      if deleting {
        ProgressView().controlSize(.small)
      } else {
        Button("Delete…", role: .destructive, action: onDelete)
          .disabled(!canDelete)
          .help(deletionBlockReason ?? "Remove this worktree with git worktree remove.")
          .accessibilityIdentifier("worktree.cleanup.delete.\(item.id)")
      }
    }
    .padding(10)
    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
  }

  private func prLabel(_ badge: PullRequestBadge) -> String {
    let state = switch badge.state {
    case .merged: "Merged"
    case .closed: "Closed"
    case .draft: "Draft"
    case .open: "Open"
    case .unknown: "Unknown"
    }
    return "PR #\(badge.number) · \(state)"
  }

  private func badge(_ text: String, tint: Color) -> some View {
    Text(verbatim: text)
      .font(.caption2.weight(.medium))
      .foregroundStyle(tint)
      .padding(.horizontal, 6)
      .padding(.vertical, 2)
      .background(tint.opacity(0.14), in: Capsule())
  }
}

private struct WorktreeDeleteConfirmSheet: View {
  let item: WorktreeStorageItem
  @Binding var deleteLocalBranch: Bool
  let onCancel: () -> Void
  let onConfirm: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Delete worktree?")
        .font(.headline)
      Text("Remove worktree “\(item.displayName)” at \(item.path)?")
        .font(.callout)
        .foregroundStyle(.secondary)
      if let branch = item.branch, WorktreeBranchCleanup.canDeleteLocalBranch(branch) {
        Toggle("Also delete local branch “\(branch)”", isOn: $deleteLocalBranch)
          .accessibilityIdentifier("worktree.cleanup.deleteLocalBranch")
      }
      HStack {
        Spacer()
        Button("Cancel", role: .cancel, action: onCancel)
          .keyboardShortcut(.cancelAction)
        Button("Delete", role: .destructive, action: onConfirm)
          .keyboardShortcut(.defaultAction)
          .buttonStyle(.borderedProminent)
          .tint(.red)
          .accessibilityIdentifier("worktree.cleanup.confirmDelete")
      }
    }
    .padding(20)
    .frame(width: 440)
  }
}

/// Presents `WorktreeCleanupSheet` on demand as a native macOS sheet without mutating window root state (`TAM-248`).
@MainActor
enum WorktreeCleanupPresenter {
  private weak static var activeSheet: NSWindow?
  private weak static var activeParent: NSWindow?

  static func present(for workspace: Workspace) {
    if let existing = activeSheet {
      existing.makeKeyAndOrderFront(nil)
      return
    }
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 680, height: 460),
      styleMask: [.titled, .closable, .resizable],
      backing: .buffered,
      defer: false
    )
    window.title = "Worktree Storage & Cleanup"
    window.isReleasedWhenClosed = false
    let model = WorktreeCleanupModel()
    let close: () -> Void = {
      model.cancelScan()
      if let parent = activeParent, let sheet = activeSheet {
        parent.endSheet(sheet)
      }
      activeSheet?.close()
      activeSheet = nil
      activeParent = nil
    }
    window.contentViewController = NSHostingController(
      rootView: WorktreeCleanupSheet(workspace: workspace, model: model, close: close)
    )
    activeSheet = window
    if let parent = NSApp.keyWindow {
      activeParent = parent
      parent.beginSheet(window) { _ in
        model.cancelScan()
        activeSheet = nil
        activeParent = nil
      }
    } else {
      window.center()
      window.makeKeyAndOrderFront(nil)
    }
  }
}
