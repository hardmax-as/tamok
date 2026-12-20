import AppKit
import SwiftUI

/// A branch or remote-tracking ref discovered via `git for-each-ref` for New Worktree / Repository Settings.
nonisolated struct LocalWorktreeRef: Identifiable, Hashable, Sendable {
  let name: String
  let isRemote: Bool
  let remoteName: String?
  let remoteBranch: String?

  var id: String {
    name
  }

  static func parse(fullRef: String, shortName: String) -> LocalWorktreeRef? {
    guard !shortName.isEmpty else { return nil }
    if fullRef.hasPrefix("refs/remotes/") {
      // Skip symbolic remote HEAD pointers like refs/remotes/origin/HEAD.
      if fullRef.hasSuffix("/HEAD") || shortName.hasSuffix("/HEAD") {
        return nil
      }
      let remainder = String(fullRef.dropFirst("refs/remotes/".count))
      guard let slash = remainder.firstIndex(of: "/") else { return nil }
      let remote = String(remainder[..<slash])
      let branch = String(remainder[remainder.index(after: slash)...])
      guard !remote.isEmpty, !branch.isEmpty else { return nil }
      return LocalWorktreeRef(name: shortName, isRemote: true, remoteName: remote, remoteBranch: branch)
    }
    if fullRef.hasPrefix("refs/heads/") {
      return LocalWorktreeRef(name: shortName, isRemote: false, remoteName: nil, remoteBranch: nil)
    }
    return nil
  }
}

struct LocalWorktreeSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Bindable var draft: LocalWorktreeDraft
  let workspace: Workspace
  @State private var showingRefPicker = false
  @State private var refQuery = ""
  @State private var showAdvanced = false

  private var filteredRefs: [LocalWorktreeRef] {
    let query = refQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return draft.availableRefs }
    return draft.availableRefs.filter { $0.name.localizedCaseInsensitiveContains(query) }
  }

  private var baseRefDisplayLabel: String {
    if let selected = draft.selectedBaseRef {
      return selected
    }
    return "Auto (\(draft.defaultBaseRefName))"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("New Worktree").font(.title2.weight(.semibold))
      LabeledContent("Main repository") {
        Text(verbatim: draft.repo.id)
          .lineLimit(1)
          .truncationMode(.middle)
          .foregroundStyle(.secondary)
      }
      TextField("New branch", text: $draft.branch, prompt: Text("feature/notes"))
        .accessibilityIdentifier("worktree.branch")
        .disabled(draft.submitting)
      LabeledContent("Destination") {
        if let path = draft.destination?.path {
          Text(verbatim: path)
            .font(.callout.monospaced())
            .lineLimit(2)
            .truncationMode(.middle)
        } else if draft.hasInvalidCustomDestination {
          Text("Enter an absolute destination directory path").foregroundStyle(.red)
        } else {
          Text(draft.branch.isEmpty ? "Enter a new branch name" : "Choose a valid topic branch name")
            .foregroundStyle(.secondary)
        }
      }

      baseRefSection
      Toggle("Open terminal tab after creating", isOn: $draft.openFirstTerminal)
        .disabled(draft.submitting)
        .accessibilityIdentifier("worktree.openFirstTerminal")
      advancedSection

      if let message = draft.message {
        Text(verbatim: message).foregroundStyle(.red).font(.callout)
      }
      if let warning = draft.warningMessage {
        Text(verbatim: warning).foregroundStyle(.secondary).font(.callout)
      }

      HStack {
        if draft.submitting {
          ProgressView().controlSize(.small)
        }
        Spacer()
        Button("Cancel") { dismiss() }
          .keyboardShortcut(.cancelAction)
          .disabled(draft.submitting)
        Button("Create Worktree") {
          Task { await draft.confirm(in: workspace) }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(draft.revision == nil || draft.destination == nil || draft.submitting || draft.created)
        .accessibilityIdentifier("worktree.create")
      }
    }
    .padding(24)
    .frame(width: 560)
    .interactiveDismissDisabled(draft.submitting)
    .onChange(of: draft.created) {
      if draft.created {
        dismiss()
      }
    }
    .task { await draft.load() }
  }

  private var baseRefSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      LabeledContent("Base ref") {
        HStack(spacing: 8) {
          Button {
            refQuery = ""
            showingRefPicker = true
          } label: {
            HStack(spacing: 6) {
              Image(systemName: draft.selectedRefObject?.isRemote == true ? "cloud" : "arrow.triangle.branch")
                .foregroundStyle(.secondary)
              Text(verbatim: baseRefDisplayLabel)
                .lineLimit(1)
                .truncationMode(.middle)
              Image(systemName: "chevron.up.chevron.down")
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
          }
          .disabled(draft.submitting)
          .accessibilityIdentifier("worktree.baseRef")
          .popover(isPresented: $showingRefPicker, arrowEdge: .bottom) {
            baseRefPopover
          }
        }
      }
      LabeledContent("Starting commit") {
        Text(verbatim: draft.revision.map { String($0.prefix(12)) }
          ?? (draft.message == nil ? "Reading commit…" : "Unavailable"))
          .font(.callout.monospaced())
          .foregroundStyle(.secondary)
      }
      if draft.canFetchRemoteBranch {
        Toggle("Fetch remote branch before creating", isOn: $draft.fetchRemoteBranch)
          .disabled(draft.submitting)
          .accessibilityIdentifier("worktree.fetchRemote")
      }
    }
  }

  private var baseRefPopover: some View {
    let locals = filteredRefs.filter { !$0.isRemote }
    let remotes = filteredRefs.filter(\.isRemote)
    return VStack(alignment: .leading, spacing: 8) {
      TextField("Filter branches and refs…", text: $refQuery)
        .textFieldStyle(.roundedBorder)
      ScrollView {
        VStack(alignment: .leading, spacing: 4) {
          refOptionRow(label: "Auto (\(draft.defaultBaseRefName))", value: nil, symbol: "sparkles")
          if !locals.isEmpty {
            Text("Local Branches").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 6)
            ForEach(locals) { ref in
              refOptionRow(label: ref.name, value: ref.name, symbol: "arrow.triangle.branch")
            }
          }
          if !remotes.isEmpty {
            Text("Remote Branches").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 6)
            ForEach(remotes) { ref in
              refOptionRow(label: ref.name, value: ref.name, symbol: "cloud")
            }
          }
        }
      }
      .frame(width: 320, height: 240)
    }
    .padding(12)
  }

  private func refOptionRow(label: String, value: String?, symbol: String) -> some View {
    let isSelected = draft.selectedBaseRef == value
    return Button {
      showingRefPicker = false
      Task { await draft.selectBaseRef(value) }
    } label: {
      HStack(spacing: 8) {
        Image(systemName: symbol)
          .foregroundStyle(.secondary)
          .frame(width: 14)
        Text(verbatim: label)
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer()
        if isSelected {
          Image(systemName: "checkmark")
            .foregroundStyle(Color.accentColor)
        }
      }
      .padding(.vertical, 4)
      .padding(.horizontal, 6)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  private var advancedSection: some View {
    DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
      VStack(alignment: .leading, spacing: 10) {
        Toggle("Copy ignored files (.env, local configs; skips build caches)", isOn: $draft.copyIgnoredFiles)
          .disabled(draft.submitting)
          .accessibilityIdentifier("worktree.copyIgnored")
        Toggle("Copy untracked files", isOn: $draft.copyUntrackedFiles)
          .disabled(draft.submitting)
          .accessibilityIdentifier("worktree.copyUntracked")
        HStack(spacing: 8) {
          TextField(
            "Destination directory",
            text: $draft.customDestinationDirectory,
            prompt: Text(verbatim: draft.repo.id + "-worktrees")
          )
          .textFieldStyle(.roundedBorder)
          .disabled(draft.submitting)
          .accessibilityIdentifier("worktree.destinationDirectory")
          Button("Choose…") { chooseDestinationDirectory() }
            .disabled(draft.submitting)
          if !draft.customDestinationDirectory.isEmpty {
            Button("Reset") { draft.customDestinationDirectory = "" }
              .disabled(draft.submitting)
          }
        }
      }
      .padding(.top, 6)
    }
  }

  private func chooseDestinationDirectory() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.canCreateDirectories = true
    panel.prompt = "Choose"
    if panel.runModal() == .OK, let url = panel.url {
      draft.customDestinationDirectory = url.path
    }
  }
}
