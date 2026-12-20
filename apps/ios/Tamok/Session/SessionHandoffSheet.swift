import SwiftUI
import TamokClient
import TamokProtocol
import UIKit

/// Identifiable sheet payload for cross-host session handoff on iPhone.
struct SessionHandoffDraft: Identifiable {
  let id = UUID()
  let coordinator: SessionHandoffCoordinator
}

extension AppModel {
  /// Paired hosts capable of participating in cross-host session handoff.
  var handoffHosts: [HostLink] {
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
          name: host.name,
          repos: host.store.repoCatalog?.repos ?? []
        )
      }
  }

  /// Builds a coordinator for handing off a session from `sourceHostId` to another paired host.
  func makeHandoffCoordinator(
    hostId sourceHostId: String,
    session: SessionSummary,
    clientOverride: SessionHandoffCoordinator.ClientFactory? = nil
  ) -> SessionHandoffCoordinator? {
    guard canHandOff(from: sourceHostId),
          let sourceHost = handoffHosts.first(where: { $0.id == sourceHostId })
    else { return nil }
    let repoName = if let root = session.repoRoot, !root.isEmpty {
      URL(fileURLWithPath: root).lastPathComponent
    } else if let cwd = session.cwd, !cwd.isEmpty {
      URL(fileURLWithPath: cwd).lastPathComponent
    } else {
      "repository"
    }
    let context = HandoffSourceContext(
      sourceHostId: sourceHost.id,
      sourceHostName: sourceHost.name,
      sessionId: session.id,
      worktreePath: nil,
      repoName: repoName,
      branch: session.branch,
      title: VTSanitizer.plainText(session.title)
    )
    let clientFactory: SessionHandoffCoordinator.ClientFactory = if let clientOverride {
      clientOverride
    } else {
      Self.makeClientFactory(for: handoffHosts)
    }
    return SessionHandoffCoordinator(
      source: context,
      destinations: handoffDestinations(excluding: sourceHost.id),
      clientForHost: clientFactory
    )
  }

  private static func makeClientFactory(for hosts: [HostLink]) -> SessionHandoffCoordinator.ClientFactory {
    let records = Dictionary(
      uniqueKeysWithValues: hosts.compactMap { host in
        host.record.map { (host.id, $0) }
      }
    )
    return { hostId in
      records[hostId].map { SessionHandoffClient(record: $0) }
    }
  }
}

/// Explicit user-confirmed sheet for handing off a session between paired hosts on iPhone.
struct SessionHandoffSheet: View {
  @Bindable var coordinator: SessionHandoffCoordinator
  @Environment(\.dismiss) private var dismiss
  @State private var copiedPrompt = false

  var body: some View {
    NavigationStack {
      Form {
        sourceSection
        if let result = coordinator.phase.result {
          completedSection(result)
        } else {
          destinationSection
          optionsSection
          noteSection
        }
        if let error = coordinator.phase.errorMessage {
          Section {
            Label(error, systemImage: "exclamationmark.triangle.fill")
              .foregroundStyle(.red)
              .font(.hanken(.footnote))
            Button("Retry Preview") {
              Task { await coordinator.preparePreview() }
            }
          }
        }
      }
      .navigationTitle("Hand Off Session")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(coordinator.phase.result == nil ? "Cancel" : "Done") {
            dismiss()
          }
        }
        if coordinator.phase.result == nil {
          ToolbarItem(placement: .confirmationAction) {
            Button("Hand Off") {
              Task { await coordinator.confirmHandOff() }
            }
            .fontWeight(.semibold)
            .disabled(!coordinator.canConfirmHandOff || coordinator.phase.isBusy)
            .accessibilityIdentifier("handoff-confirm")
          }
        }
      }
    }
    .font(.hanken(.body))
    .tint(Palette.ink)
    .presentationDetents([.large])
    .task {
      if coordinator.phase == .idle {
        await coordinator.preparePreview()
      }
    }
  }

  private var sourceSection: some View {
    Section("Source") {
      LabeledContent("Host", value: coordinator.source.sourceHostName)
      LabeledContent("Repository", value: coordinator.phase.preview?.summary.repoName ?? coordinator.source.repoName)
      LabeledContent(
        "Branch",
        value: coordinator.phase.preview?.summary.sourceBranch ?? coordinator.source.branch ?? "Loading…"
      )
      if case .preparingPreview = coordinator.phase {
        HStack(spacing: 8) {
          ProgressView()
          Text("Inspecting commits and changes…")
            .foregroundStyle(Palette.inkSecondary)
        }
      } else if let preview = coordinator.phase.preview {
        let summary = preview.summary
        LabeledContent("Unpushed Commits", value: "\(summary.unpushedCommitCount)")
        LabeledContent("Uncommitted Files", value: "\(summary.totalUncommittedFiles)")
        LabeledContent("Bundle Size", value: SessionHandoffCoordinator.formatBytes(summary.bundleBytes))
        LabeledContent(
          "Patch & Untracked",
          value: SessionHandoffCoordinator.formatBytes(summary.patchBytes + summary.untrackedBytes)
        )
      }
    }
  }

  private var destinationSection: some View {
    Section {
      Picker("Destination Host", selection: $coordinator.selectedDestinationId) {
        ForEach(coordinator.destinations) { target in
          Text(target.name).tag(target.id)
        }
      }
      if !coordinator.destinationGitRepos.isEmpty {
        Picker("Repository", selection: $coordinator.targetRepoPath) {
          ForEach(coordinator.destinationGitRepos) { repo in
            Text(repo.name).tag(repo.id)
          }
        }
      }
      TextField("Destination Repository Path", text: $coordinator.targetRepoPath)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
      TextField("Optional Branch (handoff/…)", text: $coordinator.customBranchName)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
      if let validation = coordinator.inputValidationError {
        Text(validation)
          .font(.hanken(.caption))
          .foregroundStyle(.orange)
      }
    } header: {
      Text("Destination")
    } footer: {
      Text(
        "Creates a new isolated worktree and branch on the destination host. Never modifies main or existing branches."
      )
    }
  }

  private var optionsSection: some View {
    Section("Transfer Options") {
      Toggle("Include uncommitted edits", isOn: $coordinator.includeUncommitted)
        .onChange(of: coordinator.includeUncommitted) {
          Task { await coordinator.preparePreview() }
        }
      Toggle("Include untracked text files", isOn: $coordinator.includeUntracked)
        .onChange(of: coordinator.includeUntracked) {
          Task { await coordinator.preparePreview() }
        }
      Toggle("Write HANDOFF.md", isOn: $coordinator.writeHandoffNoteFile)
    }
  }

  private var noteSection: some View {
    Section("Handoff Note (Optional)") {
      TextField("Context for the destination session…", text: $coordinator.note, axis: .vertical)
        .lineLimit(3 ... 6)
    }
  }

  private func completedSection(_ result: HandoffImportResponse) -> some View {
    Section("Handoff Complete") {
      LabeledContent("Branch", value: result.branch)
      LabeledContent("Worktree", value: result.worktreePath)
      LabeledContent("Commits", value: "\(result.appliedCommitCount)")
      LabeledContent("Patch Applied", value: result.appliedPatch ? "Yes" : "No")
      if result.appliedUntrackedCount > 0 {
        LabeledContent("Untracked Files", value: "\(result.appliedUntrackedCount)")
      }
      Text(result.readyPromptNote)
        .font(.mono(.caption))
        .textSelection(.enabled)
      Button(copiedPrompt ? "Copied Prompt Note" : "Copy Prompt Note") {
        UIPasteboard.general.string = result.readyPromptNote
        copiedPrompt = true
      }
    }
  }
}
