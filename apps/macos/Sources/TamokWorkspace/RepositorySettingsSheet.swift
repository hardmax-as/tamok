import AppKit
import SwiftUI
import TamokProtocol

/// Identifies the initial selection when opening `RepositorySettingsSheet`.
struct RepositorySettingsTarget: Identifiable, Equatable {
  let initialRepositoryPath: String?

  var id: String {
    initialRepositoryPath ?? "global"
  }
}

/// Two-column sheet for editing Global Defaults and per-repository settings (TAM-278).
struct RepositorySettingsSheet: View {
  enum Selection: Hashable {
    case global
    case repository(String)
  }

  @Environment(\.dismiss) private var dismiss
  let workspace: Workspace
  let local: LocalWorkspace
  @State private var selection: Selection
  @State private var refsByRepo: [String: [LocalWorktreeRef]] = [:]
  @State private var defaultBranchByRepo: [String: String] = [:]
  @State private var copiedVariable: String?

  init(workspace: Workspace, local: LocalWorkspace, target: RepositorySettingsTarget) {
    self.workspace = workspace
    self.local = local
    if let path = target.initialRepositoryPath {
      _selection = State(initialValue: .repository(path))
    } else {
      _selection = State(initialValue: .global)
    }
  }

  private var gitRepositories: [RepoEntry] {
    local.repos.filter { $0.kind == .git }
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        sidebarColumn
        Divider()
        detailColumn
      }
      Divider()
      HStack {
        Text("Merge and post-merge actions are always non-destructive unless you explicitly confirm them.")
          .font(.caption)
          .foregroundStyle(.secondary)
        Spacer()
        Button("Done") { dismiss() }
          .keyboardShortcut(.cancelAction)
          .accessibilityIdentifier("repoSettings.done")
      }
      .padding(.horizontal, 20)
      .padding(.vertical, 12)
    }
    .frame(width: 780, height: 560)
  }

  private var sidebarColumn: some View {
    List(selection: $selection) {
      Section {
        Label("Global Defaults", systemImage: "slider.horizontal.3")
          .tag(Selection.global)
      }
      if !gitRepositories.isEmpty {
        Section("Repositories") {
          ForEach(gitRepositories, id: \.id) { repo in
            let title = local.repositoryPreferences.displayTitle(for: repo.id, fallback: repo.name)
            let tint = local.repositoryPreferences.tintColor(for: repo.id)
            HStack(spacing: 6) {
              if let tint {
                Circle().fill(tint).frame(width: 7, height: 7)
              }
              Text(verbatim: title)
                .lineLimit(1)
                .truncationMode(.tail)
            }
            .tag(Selection.repository(repo.id))
          }
        }
      }
    }
    .listStyle(.sidebar)
    .frame(width: 220)
  }

  @ViewBuilder
  private var detailColumn: some View {
    switch selection {
    case .global:
      GlobalRepositorySettingsPane(workspace: workspace, settings: local.repositorySettings)
    case let .repository(path):
      if let repo = gitRepositories.first(where: { $0.id == path }) {
        SingleRepositorySettingsPane(
          workspace: workspace,
          local: local,
          repo: repo,
          refs: refsByRepo[repo.id] ?? [],
          defaultBranch: defaultBranchByRepo[repo.id] ?? "HEAD",
          copiedVariable: $copiedVariable
        )
        .task(id: repo.id) {
          let refs = await LocalWorktree.listRefs(repo)
          let defaultBranch = await LocalWorktree.defaultBranchName(repo)
          refsByRepo[repo.id] = refs
          defaultBranchByRepo[repo.id] = defaultBranch ?? "HEAD"
        }
      } else {
        ContentUnavailableView("Repository Unavailable", systemImage: "folder.badge.questionmark")
      }
    }
  }
}

struct GlobalRepositorySettingsPane: View {
  let workspace: Workspace
  let settings: WorkspaceRepositorySettingsStore
  @State private var directoryDraft = ""

  private var hasInvalidDirectory: Bool {
    let trimmed = directoryDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    return !trimmed.isEmpty && RepositorySettingsValidation.sanitizeDirectoryPath(trimmed) == nil
  }

  var body: some View {
    Form {
      Section("Worktree Defaults") {
        Toggle(
          "Copy ignored files to new worktrees",
          isOn: Binding(
            get: { settings.global.copyIgnoredFiles },
            set: { value in settings.updateGlobal { $0.copyIgnoredFiles = value } }
          )
        )
        Toggle(
          "Copy untracked files to new worktrees",
          isOn: Binding(
            get: { settings.global.copyUntrackedFiles },
            set: { value in settings.updateGlobal { $0.copyUntrackedFiles = value } }
          )
        )
        directoryRow
        if hasInvalidDirectory {
          Text("Enter an absolute directory path (for example /Users/you/worktrees).")
            .font(.caption)
            .foregroundStyle(.red)
        }
      }

      Section("Git Forge") {
        Picker(
          "Git Forge",
          selection: Binding(
            get: { settings.global.gitForge },
            set: { value in
              settings.updateGlobal { $0.gitForge = value }
              Task { await workspace.refreshPullRequests(activation: true) }
            }
          )
        ) {
          ForEach(GitForgePreference.allCases) { option in
            Text(verbatim: option.label).tag(option)
          }
        }
      }

      Section("Pull Requests") {
        Picker(
          "Merge strategy",
          selection: Binding(
            get: { settings.global.mergeStrategy },
            set: { value in settings.updateGlobal { $0.mergeStrategy = value } }
          )
        ) {
          ForEach(PullRequestMergeStrategy.allCases) { option in
            Text(verbatim: option.label).tag(option)
          }
        }
        Picker(
          "When a pull request is merged",
          selection: Binding(
            get: { settings.global.postMergeAction },
            set: { value in settings.updateGlobal { $0.postMergeAction = value } }
          )
        ) {
          ForEach(PostMergeWorktreeAction.allCases) { option in
            Text(verbatim: option.label).tag(option)
          }
        }
        Text(
          "Merge strategy is used only on explicit merge clicks. "
            + "Post-merge actions never delete worktrees automatically."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
    }
    .formStyle(.grouped)
    .onAppear { directoryDraft = settings.global.defaultWorktreeParentDirectory ?? "" }
  }

  private var directoryRow: some View {
    HStack(spacing: 8) {
      TextField("Default directory", text: $directoryDraft, prompt: Text("Default (<repo>-worktrees)"))
        .onChange(of: directoryDraft) { _, value in
          let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
          if trimmed.isEmpty {
            settings.updateGlobal { $0.defaultWorktreeParentDirectory = nil }
          } else if let valid = RepositorySettingsValidation.sanitizeDirectoryPath(trimmed) {
            settings.updateGlobal { $0.defaultWorktreeParentDirectory = valid }
          }
        }
      Button("Choose…") {
        if let path = RepositorySettingsSheet.chooseDirectory() {
          directoryDraft = path
          settings.updateGlobal { $0.defaultWorktreeParentDirectory = path }
        }
      }
      if !directoryDraft.isEmpty || settings.global.defaultWorktreeParentDirectory != nil {
        Button("Reset") {
          directoryDraft = ""
          settings.updateGlobal { $0.defaultWorktreeParentDirectory = nil }
        }
      }
    }
  }
}

extension RepositorySettingsSheet {
  static func chooseDirectory() -> String? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.canCreateDirectories = true
    panel.prompt = "Choose"
    return panel.runModal() == .OK ? panel.url?.path : nil
  }
}
