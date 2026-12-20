import AppKit
import SwiftUI
import TamokClient
import TamokProtocol

/// Identifiable sheet payload wrapping a `SessionHandoffCoordinator` for SwiftUI sheet presentation.
struct SessionHandoffSheetTarget: Identifiable {
  let id = UUID()
  let coordinator: SessionHandoffCoordinator
}

extension Workspace {
  /// Paired hosts capable of participating in cross-host session handoff.
  var handoffHosts: [WorkspaceHost] {
    hosts.filter(\.isPairedHandoffHost)
  }

  /// True when at least two paired hosts exist and `sourceHostId` is one of them.
  func canHandOff(from sourceHostId: String) -> Bool {
    let eligible = handoffHosts
    return eligible.count >= 2 && eligible.contains(where: { $0.id == sourceHostId })
  }

  /// Destination hosts excluding `sourceHostId`.
  func handoffDestinations(excluding sourceHostId: String) -> [HandoffHostTarget] {
    handoffHosts
      .filter { $0.id != sourceHostId }
      .map { host in
        HandoffHostTarget(
          id: host.id,
          name: host.identity.name,
          repos: host.store.repoCatalog?.repos ?? []
        )
      }
  }

  /// Finds the paired host whose catalog contains `worktreePath`, if any.
  func pairedHostOwningWorktree(_ worktreePath: String) -> WorkspaceHost? {
    handoffHosts.first { host in
      (host.store.repoCatalog?.repos ?? []).contains { repo in
        repo.id == worktreePath || repo.worktrees?.contains(where: { $0.path == worktreePath }) == true
      }
    }
  }

  /// True when a paired host owns `worktreePath` and at least one other paired host is available.
  func canHandOff(worktreePath: String) -> Bool {
    guard let sourceHost = pairedHostOwningWorktree(worktreePath) else { return false }
    return canHandOff(from: sourceHost.id)
  }

  /// Builds a coordinator for handing off a live paired session.
  func makeHandoffCoordinator(
    for key: HostSessionKey,
    clientOverride: SessionHandoffCoordinator.ClientFactory? = nil
  ) -> SessionHandoffCoordinator? {
    guard canHandOff(from: key.hostId),
          let sourceHost = handoffHosts.first(where: { $0.id == key.hostId }),
          let session = sourceHost.store.sessions[key.sessionId]
    else { return nil }
    let repoName = Self.repoName(for: session)
    let context = HandoffSourceContext(
      sourceHostId: sourceHost.id,
      sourceHostName: sourceHost.identity.name,
      sessionId: session.id,
      worktreePath: nil,
      repoName: repoName,
      branch: session.branch,
      title: VTSanitizer.plainText(session.title)
    )
    return SessionHandoffCoordinator(
      source: context,
      destinations: handoffDestinations(excluding: sourceHost.id),
      clientForHost: clientOverride ?? defaultHandoffClientFactory()
    )
  }

  /// Builds a coordinator for handing off a worktree row owned by a paired host.
  func makeHandoffCoordinator(
    forWorktreePath worktreePath: String,
    repoName: String,
    branch: String?,
    clientOverride: SessionHandoffCoordinator.ClientFactory? = nil
  ) -> SessionHandoffCoordinator? {
    guard let sourceHost = pairedHostOwningWorktree(worktreePath),
          canHandOff(from: sourceHost.id)
    else { return nil }
    let context = HandoffSourceContext(
      sourceHostId: sourceHost.id,
      sourceHostName: sourceHost.identity.name,
      sessionId: nil,
      worktreePath: worktreePath,
      repoName: repoName,
      branch: branch,
      title: branch ?? URL(fileURLWithPath: worktreePath).lastPathComponent
    )
    return SessionHandoffCoordinator(
      source: context,
      destinations: handoffDestinations(excluding: sourceHost.id),
      clientForHost: clientOverride ?? defaultHandoffClientFactory()
    )
  }

  private func defaultHandoffClientFactory() -> SessionHandoffCoordinator.ClientFactory {
    let factories = Dictionary(
      uniqueKeysWithValues: handoffHosts.compactMap { host in
        host.handoffClientFactory.map { (host.id, $0) }
      }
    )
    return { hostId in factories[hostId]?() }
  }

  private static func repoName(for session: SessionSummary) -> String {
    if let root = session.repoRoot, !root.isEmpty {
      return URL(fileURLWithPath: root).lastPathComponent
    }
    if let cwd = session.cwd, !cwd.isEmpty {
      return URL(fileURLWithPath: cwd).lastPathComponent
    }
    return "repository"
  }
}

/// Explicit user-confirmed sheet for transferring a session's branch and uncommitted work between paired hosts.
struct SessionHandoffSheet: View {
  @Bindable var coordinator: SessionHandoffCoordinator
  @Environment(\.dismiss) private var dismiss
  @State private var copiedPrompt = false

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      header
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          sourceSummarySection
          if let result = coordinator.phase.result {
            completedSection(result)
          } else {
            destinationSection
            optionsSection
            noteSection
          }
          if let error = coordinator.phase.errorMessage {
            Label(error, systemImage: "exclamationmark.triangle.fill")
              .foregroundStyle(.red)
              .font(.callout)
              .textSelection(.enabled)
          }
        }
        .padding(.vertical, 4)
      }
      Divider()
      footer
    }
    .padding(18)
    .frame(minWidth: 500, idealWidth: 540, minHeight: 460)
    .task {
      if coordinator.phase == .idle {
        await coordinator.preparePreview()
      }
    }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("Hand Off Session to Another Host")
        .font(.title3.weight(.semibold))
      Text("Transfers unpushed commits and uncommitted text changes into a new isolated worktree and branch.")
        .font(.callout)
        .foregroundStyle(.secondary)
    }
  }

  private var sourceSummarySection: some View {
    GroupBox("Source State") {
      VStack(alignment: .leading, spacing: 6) {
        LabeledContent("Source Host", value: coordinator.source.sourceHostName)
        LabeledContent("Repository", value: coordinator.phase.preview?.summary.repoName ?? coordinator.source.repoName)
        LabeledContent(
          "Branch",
          value: coordinator.phase.preview?.summary.sourceBranch ?? coordinator.source.branch ?? "Loading…"
        )
        if case .preparingPreview = coordinator.phase {
          HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Inspecting commits and uncommitted changes…")
              .font(.callout)
              .foregroundStyle(.secondary)
          }
          .padding(.top, 4)
        } else if let preview = coordinator.phase.preview {
          let summary = preview.summary
          Divider()
          LabeledContent("Unpushed Commits", value: "\(summary.unpushedCommitCount)")
          LabeledContent("Uncommitted Files", value: "\(summary.totalUncommittedFiles)")
          LabeledContent("Git Bundle Size", value: SessionHandoffCoordinator.formatBytes(summary.bundleBytes))
          LabeledContent(
            "Uncommitted Size",
            value: SessionHandoffCoordinator.formatBytes(summary.patchBytes + summary.untrackedBytes)
          )
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(6)
    }
  }

  private var destinationSection: some View {
    GroupBox("Destination") {
      VStack(alignment: .leading, spacing: 10) {
        Picker("Destination Host", selection: $coordinator.selectedDestinationId) {
          ForEach(coordinator.destinations) { target in
            Text(target.name).tag(target.id)
          }
        }
        if !coordinator.destinationGitRepos.isEmpty {
          Picker("Known Repository", selection: $coordinator.targetRepoPath) {
            ForEach(coordinator.destinationGitRepos) { repo in
              Text("\(repo.name) (\(repo.id))").tag(repo.id)
            }
          }
        }
        TextField("Destination Repository Path", text: $coordinator.targetRepoPath)
          .textFieldStyle(.roundedBorder)
        TextField("Optional Branch Name (handoff/…)", text: $coordinator.customBranchName)
          .textFieldStyle(.roundedBorder)
        Text(
          "Destination always creates a new isolated worktree and branch. "
            + "Existing branches and main are never modified."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        if let validation = coordinator.inputValidationError {
          Text(validation)
            .font(.caption)
            .foregroundStyle(.orange)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(6)
    }
  }

  private var optionsSection: some View {
    HStack(spacing: 16) {
      Toggle("Include uncommitted edits", isOn: $coordinator.includeUncommitted)
      Toggle("Include untracked text files", isOn: $coordinator.includeUntracked)
      Toggle("Write HANDOFF.md", isOn: $coordinator.writeHandoffNoteFile)
    }
    .font(.callout)
    .onChange(of: coordinator.includeUncommitted) {
      Task { await coordinator.preparePreview() }
    }
    .onChange(of: coordinator.includeUntracked) {
      Task { await coordinator.preparePreview() }
    }
  }

  private var noteSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Handoff Note (Optional)")
        .font(.callout.weight(.medium))
      TextEditor(text: $coordinator.note)
        .font(.body)
        .frame(minHeight: 72, maxHeight: 110)
        .overlay(
          RoundedRectangle(cornerRadius: 6)
            .strokeBorder(.quaternary, lineWidth: 1)
        )
    }
  }

  private func completedSection(_ result: HandoffImportResponse) -> some View {
    GroupBox("Handoff Complete") {
      VStack(alignment: .leading, spacing: 8) {
        Label(
          "Created isolated worktree on \(coordinator.selectedDestination?.name ?? "destination").",
          systemImage: "checkmark.circle.fill"
        )
        .foregroundStyle(.green)
        .font(.callout.weight(.medium))
        LabeledContent("Branch", value: result.branch)
        LabeledContent("Worktree", value: result.worktreePath)
        LabeledContent("Commits", value: "\(result.appliedCommitCount)")
        LabeledContent("Patch Applied", value: result.appliedPatch ? "Yes" : "No")
        if result.appliedUntrackedCount > 0 {
          LabeledContent("Untracked Files", value: "\(result.appliedUntrackedCount)")
        }
        Divider()
        Text("Ready Prompt Note")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
        Text(result.readyPromptNote)
          .font(.caption.monospaced())
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
        Button(copiedPrompt ? "Copied Prompt Note" : "Copy Prompt Note") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(result.readyPromptNote, forType: .string)
          copiedPrompt = true
        }
        .buttonStyle(.bordered)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(6)
    }
  }

  private var footer: some View {
    HStack {
      if case .transferring = coordinator.phase {
        ProgressView().controlSize(.small)
        Text("Transferring to \(coordinator.selectedDestination?.name ?? "destination")…")
          .font(.callout)
          .foregroundStyle(.secondary)
      }
      Spacer()
      if coordinator.phase.result != nil {
        Button("Done") { dismiss() }
          .keyboardShortcut(.defaultAction)
      } else {
        Button("Cancel") { dismiss() }
          .keyboardShortcut(.cancelAction)
        if coordinator.phase.errorMessage != nil {
          Button("Retry") {
            Task { await coordinator.preparePreview() }
          }
        }
        Button("Hand Off") {
          Task { await coordinator.confirmHandOff() }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(!coordinator.canConfirmHandOff || coordinator.phase.isBusy)
        .accessibilityIdentifier("handoff-confirm")
      }
    }
  }
}
