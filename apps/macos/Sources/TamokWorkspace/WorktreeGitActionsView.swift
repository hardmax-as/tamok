import AppKit
import SwiftUI

/// Compact Commit, Push, and Open PR box docked inside the Changes inspector.
/// Every Git mutation requires an explicit click; pushing directly to main/master asks confirmation first.
struct WorktreeGitActionsView: View {
  @Bindable var store: WorktreeGitActionStore
  let folder: String
  let baseBranch: String?
  let onRefresh: () async -> Void

  @State private var confirmDefaultBranchPush = false
  @State private var showingPRSheet = false

  private var canCommitNow: Bool {
    guard store.busyAction == nil, let status = store.status else { return false }
    let hasMessage = !store.commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let hasChanges = store.stageAll ? status.canCommitStageAll : status.canCommitStagedOnly
    return hasMessage && hasChanges
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let status = store.status {
        commitComposer(status: status)
        actionRow(status: status)
      }
      feedbackBanner
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("inspector.changes.gitActions")
    .task(id: folder) {
      await store.load(root: folder)
    }
    .confirmationDialog(
      "Push directly to \(store.status?.branch ?? "default branch")?",
      isPresented: $confirmDefaultBranchPush,
      titleVisibility: .visible
    ) {
      Button("Push to \(store.status?.branch ?? "branch")", role: .destructive) {
        Task { await store.push(allowProtectedBranch: true, onRefresh: onRefresh) }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("You are on the default branch. Confirm that you want to push these commits directly.")
    }
    .sheet(isPresented: $showingPRSheet) {
      OpenPullRequestSheet(
        defaultTitle: suggestedPRTitle,
        defaultBaseBranch: baseBranch ?? "main",
        busy: store.busyAction != nil,
        onCancel: { showingPRSheet = false },
        onCreate: { title, body, base, draft in
          Task {
            let ok = await store.openPullRequest(
              title: title, body: body, baseBranch: base, draft: draft, onRefresh: onRefresh
            )
            if ok {
              showingPRSheet = false
            }
          }
        }
      )
    }
  }

  private var suggestedPRTitle: String {
    if let subject = store.status?.latestCommitSubject, !subject.isEmpty {
      return subject
    }
    guard let branch = store.status?.branch else { return "" }
    return branch
      .replacingOccurrences(of: "-", with: " ")
      .replacingOccurrences(of: "_", with: " ")
      .replacingOccurrences(of: "/", with: ": ")
  }

  private func commitComposer(status: WorktreeGitStatus) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      TextField("Commit message…", text: $store.commitMessage, axis: .vertical)
        .lineLimit(1 ... 3)
        .textFieldStyle(.roundedBorder)
        .font(.callout)
        .disabled(store.busyAction != nil)
        .accessibilityIdentifier("inspector.changes.commitMessage")
      HStack(spacing: 8) {
        Toggle("Stage all", isOn: $store.stageAll)
          .toggleStyle(.checkbox)
          .controlSize(.small)
          .font(.caption)
          .disabled(store.busyAction != nil)
          .accessibilityIdentifier("inspector.changes.stageAll")
        Spacer(minLength: 4)
        statusBadge(status)
      }
    }
  }

  @ViewBuilder
  private func statusBadge(_ status: WorktreeGitStatus) -> some View {
    let total = status.stagedCount + status.unstagedCount + status.untrackedCount
    if total > 0 {
      Text(verbatim: "\(total) changed")
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
    } else if status.aheadCount > 0 {
      Text(verbatim: "↑\(status.aheadCount) ahead")
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
    } else {
      Text("Clean")
        .font(.caption2)
        .foregroundStyle(.tertiary)
    }
  }

  private func actionRow(status: WorktreeGitStatus) -> some View {
    HStack(spacing: 6) {
      Button {
        Task { await store.commit(onRefresh: onRefresh) }
      } label: {
        Label("Commit", systemImage: "checkmark.circle")
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.borderedProminent)
      .controlSize(.small)
      .disabled(!canCommitNow)
      .accessibilityIdentifier("inspector.changes.commitButton")

      Button {
        if status.isDefaultBranch {
          confirmDefaultBranchPush = true
        } else {
          Task { await store.push(onRefresh: onRefresh) }
        }
      } label: {
        let pushLabel = status.aheadCount > 0 ? "Push ↑\(status.aheadCount)" : "Push"
        Label(pushLabel, systemImage: "arrow.up.circle")
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .disabled(store.busyAction != nil || !status.canPush)
      .accessibilityIdentifier("inspector.changes.pushButton")

      Button {
        showingPRSheet = true
      } label: {
        Label("Open PR", systemImage: "arrow.triangle.pull")
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .disabled(store.busyAction != nil || !status.canOpenPullRequest)
      .accessibilityIdentifier("inspector.changes.openPRButton")
    }
  }

  @ViewBuilder
  private var feedbackBanner: some View {
    if let busy = store.busyAction {
      HStack(spacing: 6) {
        ProgressView().controlSize(.mini)
        Text(verbatim: busy).font(.caption).foregroundStyle(.secondary)
      }
    } else if let error = store.errorMessage {
      HStack(alignment: .top, spacing: 6) {
        Image(systemName: "exclamationmark.triangle.fill")
          .font(.caption)
          .foregroundStyle(.red)
        Text(verbatim: error)
          .font(.caption)
          .foregroundStyle(.primary)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 4)
        Button { store.dismissBanner() } label: {
          Image(systemName: "xmark").font(.caption2)
        }
        .buttonStyle(.plain)
      }
      .padding(7)
      .background(.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    } else if let outcome = store.lastOutcome {
      HStack(alignment: .center, spacing: 6) {
        Image(systemName: "checkmark.circle.fill")
          .font(.caption)
          .foregroundStyle(.green)
        Text(verbatim: outcome.summary)
          .font(.caption.weight(.medium))
          .lineLimit(1)
        Spacer(minLength: 4)
        if let url = outcome.url {
          Button("Open") { NSWorkspace.shared.open(url) }
            .buttonStyle(.link)
            .font(.caption)
        }
        Button { store.dismissBanner() } label: {
          Image(systemName: "xmark").font(.caption2)
        }
        .buttonStyle(.plain)
      }
      .padding(7)
      .background(.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
  }
}

private struct OpenPullRequestSheet: View {
  @State private var title: String
  @State private var bodyText = ""
  @State private var baseBranch: String
  @State private var draft = true
  let busy: Bool
  let onCancel: () -> Void
  let onCreate: (String, String, String, Bool) -> Void

  init(
    defaultTitle: String,
    defaultBaseBranch: String,
    busy: Bool,
    onCancel: @escaping () -> Void,
    onCreate: @escaping (String, String, String, Bool) -> Void
  ) {
    _title = State(initialValue: defaultTitle)
    _baseBranch = State(initialValue: defaultBaseBranch)
    self.busy = busy
    self.onCancel = onCancel
    self.onCreate = onCreate
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Open Pull Request")
        .font(.headline)
      VStack(alignment: .leading, spacing: 4) {
        Text("Title").font(.caption).foregroundStyle(.secondary)
        TextField("Pull request title", text: $title)
          .textFieldStyle(.roundedBorder)
      }
      VStack(alignment: .leading, spacing: 4) {
        Text("Base Branch").font(.caption).foregroundStyle(.secondary)
        TextField("main", text: $baseBranch)
          .textFieldStyle(.roundedBorder)
      }
      VStack(alignment: .leading, spacing: 4) {
        Text("Description").font(.caption).foregroundStyle(.secondary)
        TextEditor(text: $bodyText)
          .font(.callout)
          .frame(height: 96)
          .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
              .strokeBorder(.quaternary, lineWidth: 1)
          )
      }
      Toggle("Open as Draft PR", isOn: $draft)
        .toggleStyle(.checkbox)
      HStack {
        Spacer()
        Button("Cancel", action: onCancel)
          .keyboardShortcut(.cancelAction)
        Button("Create Pull Request") {
          onCreate(title, bodyText, baseBranch, draft)
        }
        .buttonStyle(.borderedProminent)
        .disabled(busy || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .keyboardShortcut(.defaultAction)
      }
    }
    .padding(18)
    .frame(width: 420)
  }
}
