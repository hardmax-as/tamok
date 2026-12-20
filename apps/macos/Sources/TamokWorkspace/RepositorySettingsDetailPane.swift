import AppKit
import SwiftUI
import TamokProtocol

/// Per-repository settings editor pane displayed inside `RepositorySettingsSheet` (TAM-278).
struct SingleRepositorySettingsPane: View {
  let workspace: Workspace
  let local: LocalWorkspace
  let repo: RepoEntry
  let refs: [LocalWorktreeRef]
  let defaultBranch: String
  @Binding var copiedVariable: String?
  @State private var directoryDraft = ""

  private var settings: WorkspaceRepositorySettingsStore {
    local.repositorySettings
  }

  private var currentOverride: RepositorySettingsOverride {
    settings.override(for: repo.id)
  }

  private var hasInvalidDirectory: Bool {
    let trimmed = directoryDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    return !trimmed.isEmpty && RepositorySettingsValidation.sanitizeDirectoryPath(trimmed) == nil
  }

  private var activeCheckoutPath: String {
    if let open = workspace.folderContext,
       local.terminalEnvironmentPaths(for: open).rootPath == repo.id
    {
      return open
    }
    return repo.id
  }

  var body: some View {
    Form {
      headerSection
      baseBranchSection
      worktreeSection
      forgeAndPullRequestSection
      environmentSection
    }
    .formStyle(.grouped)
    .onChange(of: repo.id, initial: true) {
      directoryDraft = currentOverride.defaultDirectory ?? ""
    }
  }

  private var headerSection: some View {
    Section {
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: local.repositoryPreferences.displayTitle(for: repo.id, fallback: repo.name))
            .font(.headline)
          Text(verbatim: repo.id)
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        }
        Spacer()
        Button("Reset Overrides") {
          directoryDraft = ""
          settings.resetOverride(for: repo.id)
          Task { await workspace.refreshPullRequests(activation: true) }
        }
        .disabled(currentOverride.isEmpty)
      }
    }
  }

  private var baseBranchSection: some View {
    Section("Base Branch") {
      Picker(
        "Base branch",
        selection: Binding<String?>(
          get: { currentOverride.baseBranch },
          set: { value in settings.updateOverride(for: repo.id) { $0.baseBranch = value } }
        )
      ) {
        Text(verbatim: "Auto (\(defaultBranch))").tag(String?.none)
        if !refs.isEmpty {
          Divider()
          ForEach(refs) { ref in
            Text(verbatim: ref.name).tag(Optional(ref.name))
          }
        }
      }
    }
  }

  private var worktreeSection: some View {
    Section("Worktree") {
      boolOverridePicker(
        label: "Copy ignored files to new worktrees",
        globalValue: settings.global.copyIgnoredFiles,
        overrideValue: currentOverride.copyIgnoredFiles,
        keyPath: \.copyIgnoredFiles
      )
      boolOverridePicker(
        label: "Copy untracked files to new worktrees",
        globalValue: settings.global.copyUntrackedFiles,
        overrideValue: currentOverride.copyUntrackedFiles,
        keyPath: \.copyUntrackedFiles
      )
      HStack(spacing: 8) {
        TextField(
          "Default directory",
          text: $directoryDraft,
          prompt: Text(verbatim: settings.global.defaultWorktreeParentDirectory ?? (repo.id + "-worktrees"))
        )
        .onChange(of: directoryDraft) { _, value in
          let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
          if trimmed.isEmpty {
            settings.updateOverride(for: repo.id) { $0.defaultDirectory = nil }
          } else if let valid = RepositorySettingsValidation.sanitizeDirectoryPath(trimmed) {
            settings.updateOverride(for: repo.id) { $0.defaultDirectory = valid }
          }
        }
        Button("Choose…") {
          if let path = RepositorySettingsSheet.chooseDirectory() {
            directoryDraft = path
            settings.updateOverride(for: repo.id) { $0.defaultDirectory = path }
          }
        }
        if !directoryDraft.isEmpty || currentOverride.defaultDirectory != nil {
          Button("Reset") {
            directoryDraft = ""
            settings.updateOverride(for: repo.id) { $0.defaultDirectory = nil }
          }
        }
      }
      if hasInvalidDirectory {
        Text("Enter an absolute directory path (for example /Users/you/worktrees).")
          .font(.caption)
          .foregroundStyle(.red)
      }
    }
  }

  private var forgeAndPullRequestSection: some View {
    Section("Git Forge & Pull Requests") {
      Picker(
        "Git Forge",
        selection: Binding<GitForgePreference?>(
          get: { currentOverride.gitForge },
          set: { value in
            settings.updateOverride(for: repo.id) { $0.gitForge = value }
            Task { await workspace.refreshPullRequests(activation: true) }
          }
        )
      ) {
        Text(verbatim: "Global (\(settings.global.gitForge.label))").tag(GitForgePreference?.none)
        Divider()
        ForEach(GitForgePreference.allCases) { option in
          Text(verbatim: option.label).tag(Optional(option))
        }
      }

      Picker(
        "Merge strategy",
        selection: Binding<PullRequestMergeStrategy?>(
          get: { currentOverride.mergeStrategy },
          set: { value in settings.updateOverride(for: repo.id) { $0.mergeStrategy = value } }
        )
      ) {
        Text(verbatim: "Global (\(settings.global.mergeStrategy.label))").tag(PullRequestMergeStrategy?.none)
        Divider()
        ForEach(PullRequestMergeStrategy.allCases) { option in
          Text(verbatim: option.label).tag(Optional(option))
        }
      }

      Picker(
        "When a pull request is merged",
        selection: Binding<PostMergeWorktreeAction?>(
          get: { currentOverride.postMergeAction },
          set: { value in settings.updateOverride(for: repo.id) { $0.postMergeAction = value } }
        )
      ) {
        Text(verbatim: "Global (\(settings.global.postMergeAction.label))").tag(PostMergeWorktreeAction?.none)
        Divider()
        ForEach(PostMergeWorktreeAction.allCases) { option in
          Text(verbatim: option.label).tag(Optional(option))
        }
      }
      Text(
        "Merge strategy is used only on explicit merge clicks. Post-merge actions never delete worktrees automatically."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }

  private var environmentSection: some View {
    let envPaths = local.terminalEnvironmentPaths(for: activeCheckoutPath)
    return Section("Environment Variables") {
      envVariableRow(name: "TAMOK_WORKTREE_PATH", value: envPaths.worktreePath)
      envVariableRow(name: "TAMOK_ROOT_PATH", value: envPaths.rootPath)
      Text("Injected automatically into every local terminal started from this repository.")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
  }

  private func envVariableRow(name: String, value: String) -> some View {
    let isCopied = copiedVariable == name
    return HStack(spacing: 8) {
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: name).font(.callout.monospaced().weight(.medium))
        Text(verbatim: value)
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
      Spacer()
      Button {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        copiedVariable = name
        Task {
          try? await Task.sleep(for: .seconds(1.5))
          if copiedVariable == name {
            copiedVariable = nil
          }
        }
      } label: {
        Label(isCopied ? "Copied" : "Copy", systemImage: isCopied ? "checkmark" : "doc.on.doc")
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
    }
  }

  private func boolOverridePicker(
    label: String,
    globalValue: Bool,
    overrideValue: Bool?,
    keyPath: WritableKeyPath<RepositorySettingsOverride, Bool?>
  ) -> some View {
    Picker(
      label,
      selection: Binding<Bool?>(
        get: { overrideValue },
        set: { value in settings.updateOverride(for: repo.id) { $0[keyPath: keyPath] = value } }
      )
    ) {
      Text(verbatim: "Global (\(globalValue ? "Yes" : "No"))").tag(Bool?.none)
      Divider()
      Text("Yes").tag(Optional(true))
      Text("No").tag(Optional(false))
    }
  }
}
