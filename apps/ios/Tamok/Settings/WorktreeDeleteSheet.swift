import SwiftUI
import TamokClient
import TamokProtocol

struct WorktreeCleanupRow: View {
  let item: WorktreeCleanupItem
  let onRequestDelete: () -> Void

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 6) {
          Text(verbatim: item.repositoryName)
            .font(.hanken(.caption, weight: .semibold))
            .foregroundStyle(Palette.inkSecondary)
          statusBadge
        }
        Text(verbatim: item.displayBranch)
          .font(.hanken(.subheadline, weight: .semibold))
          .foregroundStyle(Palette.ink)
          .lineLimit(2)
        HStack(spacing: 6) {
          Text(verbatim: WorktreeCleanupView.formatBytes(item.diskBytes))
            .monospacedDigit()
          if let last = item.lastActivity {
            Text(verbatim: "·")
            Text(last, style: .relative)
          }
        }
        .font(.hanken(.caption))
        .foregroundStyle(Palette.inkSecondary)

        if let reason = item.deletionBlockReason {
          Label(reason, systemImage: "lock.fill")
            .font(.hanken(.caption2))
            .foregroundStyle(Palette.inkTertiary)
        }
      }
      Spacer(minLength: 8)
      if item.canDelete {
        Button(role: .destructive, action: onRequestDelete) {
          Image(systemName: "trash")
            .font(.system(size: 15, weight: .medium))
            .padding(8)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Delete \(item.displayBranch)")
        .accessibilityIdentifier("worktree-delete-\(item.displayBranch)")
      }
    }
    .padding(.vertical, 2)
  }

  @ViewBuilder
  private var statusBadge: some View {
    if item.isMainCheckout {
      badge("Default", tint: Palette.inkSecondary)
    } else if item.isSafeToClean {
      badge("Merged", tint: Palette.done)
    } else if let count = item.dirtyFileCount, count > 0 {
      badge("\(count) dirty", tint: Palette.needsYou)
    } else if item.dirtyFileCount == nil {
      badge("Status unknown", tint: Palette.needsYou)
    } else if let pr = item.pullRequest {
      badge("#\(pr.number) \(pr.state.rawValue)", tint: Palette.inkSecondary)
    }
  }

  private func badge(_ text: String, tint: Color) -> some View {
    Text(verbatim: text)
      .font(.hanken(.caption2, weight: .semibold))
      .foregroundStyle(tint)
      .padding(.horizontal, 6)
      .padding(.vertical, 2)
      .background(tint.opacity(0.14), in: Capsule())
  }
}

struct WorktreeDeleteSheet: View {
  let host: HostLink
  let item: WorktreeCleanupItem
  let onDeleted: (String) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var requireDirtyForce: Bool
  @State private var isDeleting = false
  @State private var errorMessage: String?

  init(host: HostLink, item: WorktreeCleanupItem, onDeleted: @escaping (String) -> Void) {
    self.host = host
    self.item = item
    self.onDeleted = onDeleted
    _requireDirtyForce = State(initialValue: item.isDirty)
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          LabeledContent("Repository", value: item.repositoryName)
          LabeledContent("Branch", value: item.displayBranch)
          LabeledContent("Disk space", value: WorktreeCleanupView.formatBytes(item.diskBytes))
          VStack(alignment: .leading, spacing: 4) {
            Text("Path")
              .font(.hanken(.caption))
              .foregroundStyle(Palette.inkSecondary)
            Text(verbatim: item.path)
              .font(.system(.caption, design: .monospaced))
              .foregroundStyle(Palette.ink)
              .lineLimit(3)
              .truncationMode(.middle)
          }
        } header: {
          Text("Worktree on \(host.name)")
        }
        .listRowBackground(Palette.card)

        if requireDirtyForce {
          Section {
            Label {
              if let count = item.dirtyFileCount, count > 0 {
                Text(
                  "This worktree has \(count) uncommitted or untracked "
                    + "\(count == 1 ? "file" : "files"). Force-deleting it permanently removes those local changes."
                )
              } else {
                Text(
                  "Git status could not be verified or changed since the scan. "
                    + "Force-deleting may discard uncommitted files."
                )
              }
            } icon: {
              Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Palette.failed)
            }
            .font(.hanken(.footnote))
          }
          .listRowBackground(Palette.card)
        }

        if let errorMessage {
          Section {
            Text(verbatim: errorMessage)
              .font(.hanken(.footnote))
              .foregroundStyle(Palette.failed)
          }
          .listRowBackground(Palette.card)
        }

        Section {
          Button(role: .destructive) {
            Task { await confirmDelete() }
          } label: {
            HStack {
              Spacer()
              if isDeleting {
                ProgressView()
              } else {
                Text(requireDirtyForce ? "Force Delete Worktree" : "Delete Worktree")
                  .font(.hanken(.body, weight: .semibold))
              }
              Spacer()
            }
          }
          .disabled(isDeleting)
          .accessibilityIdentifier("worktree-delete-confirm")
        }
        .listRowBackground(Palette.card)
      }
      .settingsStyle()
      .navigationTitle("Delete Worktree")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
            .disabled(isDeleting)
        }
      }
    }
    .presentationDetents([.medium, .large])
  }

  private func confirmDelete() async {
    isDeleting = true
    errorMessage = nil
    defer { isDeleting = false }
    do {
      try await host.client.removeWorktree(
        repositoryRoot: item.repositoryRoot,
        path: item.path,
        confirmDirty: requireDirtyForce
      )
      onDeleted(item.path)
      dismiss()
    } catch {
      errorMessage = error.message
      if !requireDirtyForce, error.message.localizedCaseInsensitiveContains("confirm before deleting") {
        requireDirtyForce = true
      }
    }
  }
}
