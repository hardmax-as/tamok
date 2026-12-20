import SwiftUI
import TamokClient
import TamokProtocol

struct LocalRepositoryRows: View {
  @State private var expanded: [String: Bool] = [:]
  @State private var collapsedGroups: Set<String> = []
  @State private var dropTargetPath: String?
  @State private var handoffTarget: SessionHandoffSheetTarget?
  @FocusedBinding(\.worktreeDraft) private var focusedWorktreeDraft
  @Environment(\.sidebarDragAutoScroller) var dragAutoScroller
  let workspace: Workspace
  let local: LocalWorkspace
  /// Owned by the sidebar's list, which presents its prompts (TAM-186).
  var editor = PlaceGroupEditor()
  var onNewWorktree: ((RepoEntry) -> Void)?
  var filter: SidebarWorktreeFilter = .all
  var searchQuery = SidebarSearchQuery("")
  var onClearFilter: (() -> Void)?

  /// The checkout shown in the main area. It follows the active local tab.
  private var openPath: String? {
    workspace.folderContext
  }

  var body: some View {
    let arranged = workspace.arrangedPlaces
    let grouping = workspace.placeGrouping(arranged.others)
    Group {
      if filter == .all, searchQuery.isEmpty {
        unfilteredSections(arranged: arranged, grouping: grouping)
      } else {
        filteredSections(arranged: arranged, grouping: grouping)
      }
    }
    .sheet(item: $handoffTarget) { target in
      SessionHandoffSheet(coordinator: target.coordinator)
    }
  }

  /// A repository or folder at the top level, with hover actions, menus, keyboard and VoiceOver support.
  @ViewBuilder
  private func place(_ path: String, section: [String], pinned: Bool) -> some View {
    let repo = local.repos.first { $0.id == path }
    let defaultTitle = repo?.name ?? URL(filePath: path).lastPathComponent
    let displayTitle = local.repositoryPreferences.displayTitle(for: path, fallback: defaultTitle)
    let tintColor = local.repositoryPreferences.tintColor(for: path)
    let isGitRepository = repo?.kind == .git
    Group {
      if let repo, repo.kind == .git {
        repositorySection(
          repo, displayTitle: displayTitle, tintColor: tintColor,
          trees: repo.worktrees ?? [], pinned: pinned
        )
      } else {
        placeRow(
          path, defaultTitle: defaultTitle, displayTitle: displayTitle,
          tintColor: tintColor, pinned: pinned
        )
      }
    }
    .contextMenu {
      placeContextMenu(
        path: path, defaultTitle: defaultTitle, displayTitle: displayTitle,
        isGitRepository: isGitRepository, pinned: pinned
      )
    }
    .accessibilityAction(named: pinned ? "Unpin" : "Pin") { local.places.update { $0.togglePin(path) } }
    .accessibilityAction(named: "Customize Appearance…") {
      requestAppearance(path: path, defaultTitle: defaultTitle)
    }
    .accessibilityAction(named: "Move Up") {
      local.places.update { $0.step(path, by: -1, in: section, pinnedSection: pinned) }
    }
    .accessibilityAction(named: "Move Down") {
      local.places.update { $0.step(path, by: 1, in: section, pinnedSection: pinned) }
    }
    .accessibilityAction(named: "Remove from Workspace…") { requestRemove(path: path, name: displayTitle) }
  }

  private func repositorySection(
    _ repo: RepoEntry, displayTitle: String, tintColor: Color?,
    trees: [WorktreeEntry], pinned: Bool
  ) -> some View {
    let matchedTrees = matchingWorktrees(in: repo, displayTitle: displayTitle, trees: trees)
    let visibleTrees = searchQuery.isEmpty
      ? workspace.worktreeArchive.orderedActiveWorktrees(from: matchedTrees)
      : matchedTrees
    let archivedTrees = (filter == .all && searchQuery.isEmpty)
      ? workspace.worktreeArchive.archivedWorktrees(in: repo)
      : []
    let isExpanded = (filter == .all && searchQuery.isEmpty) ? (expanded[repo.id] ?? false) : true
    let groups = workspace.hoistingNeedsYou(WorktreeGrouping.groups(visibleTrees))
    let selected = matchedTrees.first { $0.path == openPath }
    let repoPaths = [repo.id] + visibleTrees.map(\.path)
    return VStack(alignment: .leading, spacing: 2) {
      repositoryHeader(
        repo: repo, displayTitle: displayTitle, tintColor: tintColor,
        repoPaths: repoPaths, pinned: pinned
      )
      if isExpanded {
        repositoryChildren(repo: repo, groups: groups)
        if !archivedTrees.isEmpty {
          ArchivedWorktreesSection(repoID: repo.id, archivedTrees: archivedTrees) { row in
            worktreeRow(row, repoRoot: repo.id, repoName: repo.name)
          }
        }
      }
    }
    .onChange(of: selected?.path, initial: true) {
      guard let selected else { return }
      expanded[repo.id] = true
      if let prefix = groups.first(where: { $0.rows.contains { $0.path == selected.path } })?.prefix {
        collapsedGroups.remove(groupKey(repo.id, prefix))
      }
    }
  }

  private func repositoryChildren(repo: RepoEntry, groups: [WorktreeGroup]) -> some View {
    ForEach(groups) { group in
      if let prefix = group.prefix {
        let isGroupExpanded = !collapsedGroups.contains(groupKey(repo.id, prefix))
        let groupPaths = group.rows.map(\.path)
        let collapsedAgents = isGroupExpanded ? [] : workspace.runningAgents(in: groupPaths)
        let collapsedWorking = isGroupExpanded ? [] : workspace.workingAgentMarks(in: groupPaths)
        let collapsedNeedsYou = isGroupExpanded ? [] : workspace.needsYouAgentMarks(in: groupPaths)
        VStack(alignment: .leading, spacing: 2) {
          Button {
            toggleGroup(repo.id, prefix)
          } label: {
            HStack(spacing: 5) {
              Image(systemName: isGroupExpanded ? "chevron.down" : "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 12, height: 16)
                .accessibilityHidden(true)
              Text(verbatim: prefix)
                .font(.callout)
                .foregroundStyle(.secondary)
              ForEach(collapsedAgents, id: \.self) {
                SidebarAgentMark(
                  mark: $0,
                  installed: workspace.installedMark($0),
                  size: 12,
                  isWorking: collapsedWorking.contains($0),
                  needsYou: collapsedNeedsYou.contains($0)
                )
                .fixedSize()
              }
              Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(Text(verbatim: "Branch group, \(prefix), \(group.rows.count) checkouts"))
          .accessibilityValue(isGroupExpanded ? Text("Expanded") : Text("Collapsed"))
          .accessibilityIdentifier("local.branchGroup." + repo.id + "." + prefix)

          if isGroupExpanded {
            ForEach(group.rows) { worktreeRow($0, repoRoot: repo.id, repoName: repo.name).padding(.leading, 4) }
          }
        }
        .padding(.leading, 12)
      } else {
        ForEach(group.rows) { worktreeRow($0, repoRoot: repo.id, repoName: repo.name).padding(.leading, 4) }
      }
    }
  }

  private func placeRow(
    _ path: String, defaultTitle: String, displayTitle: String,
    tintColor: Color?, pinned: Bool
  ) -> some View {
    let selected = openPath == path
    let agents = workspace.runningAgents(in: path)
    let workingAgents = workspace.workingAgentMarks(in: path)
    let needsYouAgents = workspace.needsYouAgentMarks(in: path)
    let canStartTab = local.canStart && LocalRepositories.directoryExists(path)
    return SidebarPlaceHeader(
      path: path,
      title: displayTitle,
      kind: .folder,
      repositoryPath: nil,
      tintColor: tintColor,
      agents: agents,
      workingAgents: workingAgents,
      needsYouAgents: needsYouAgents,
      selected: selected,
      addHelp: "New Terminal Tab",
      addEnabled: canStartTab,
      isExpanded: nil,
      workspace: workspace,
      resourcePaths: [path],
      onSelect: { workspace.chooseFolder(path) },
      onAdd: { workspace.newTerminal(in: path) },
      onToggleExpand: nil,
      menuEntries: {
        folderMenuEntries(
          path: path, defaultTitle: defaultTitle, displayTitle: displayTitle,
          pinned: pinned, canStartTab: canStartTab
        )
      }
    )
    .accessibilityAction(named: "New Terminal Tab") {
      if canStartTab {
        workspace.newTerminal(in: path)
      }
    }
    .listRowBackground(SidebarSelection(visible: selected))
  }

  private func groupKey(_ repo: String, _ prefix: String) -> String {
    repo + "\u{0}" + prefix
  }

  private func toggleGroup(_ repo: String, _ prefix: String) {
    let key = groupKey(repo, prefix)
    if collapsedGroups.remove(key) == nil {
      collapsedGroups.insert(key)
    }
  }

  /// Leading inset inside a worktree row so `SidebarSelection`'s accent bar never overlaps the branch/PR icon.
  static let worktreeContentLeading: CGFloat = 11

  static func accessibleName(_ title: String, agents: [AgentIdentity.Mark]) -> String? {
    guard !agents.isEmpty else { return nil }
    return ([title] + agents.map { WorktreeRowStatus.agentName($0) + " running" }).joined(separator: ", ")
  }
}

extension LocalRepositoryRows {
  func worktreeRow(_ row: WorktreeRow, repoRoot: String, repoName: String) -> some View {
    let selected = openPath == row.path
    return WorktreeRowView(
      row: row, status: workspace.rowStatus(row), selected: selected, installedMark: workspace.installedMark,
      workspace: workspace
    ) {
      workspace.chooseFolder(row.path)
    }
    .padding(.leading, Self.worktreeContentLeading)
    .padding(.trailing, 8)
    .padding(.vertical, 3)
    .background(SidebarSelection(visible: selected, horizontalInset: 0))
    .contextMenu {
      WorktreeContextMenu(
        workspace: workspace, local: local, row: row, repoRoot: repoRoot, repoName: repoName
      ) { target in
        handoffTarget = target
      }
    }
    .accessibilityIdentifier("local.folder." + row.path)
  }
}

extension LocalRepositoryRows {
  func repositoryHeader(
    repo: RepoEntry, displayTitle: String, tintColor: Color?,
    repoPaths: [String], pinned: Bool
  ) -> some View {
    let isExpanded = (filter == .all && searchQuery.isEmpty) ? (expanded[repo.id] ?? false) : true
    return SidebarPlaceHeader(
      path: repo.id,
      title: displayTitle,
      kind: .repository,
      repositoryPath: repo.id,
      tintColor: tintColor,
      agents: workspace.runningAgents(in: repoPaths),
      workingAgents: workspace.workingAgentMarks(in: repoPaths),
      needsYouAgents: workspace.needsYouAgentMarks(in: repoPaths),
      selected: false,
      addHelp: "New Worktree…",
      addEnabled: true,
      isExpanded: isExpanded,
      workspace: workspace,
      resourcePaths: repoPaths,
      onSelect: {
        let next = !isExpanded
        expanded[repo.id] = next
        if next {
          workspace.chooseFolder(repo.id)
        }
      },
      onAdd: { openWorktreeSheet(for: repo) },
      onToggleExpand: { expanded[repo.id] = !isExpanded },
      menuEntries: { repositoryMenuEntries(repo: repo, displayTitle: displayTitle, pinned: pinned) }
    )
    .accessibilityAction(named: "New Worktree…") { openWorktreeSheet(for: repo) }
    .accessibilityAction(named: "Repository Settings…") { requestRepositorySettings(path: repo.id) }
  }

  /// Places in one section, reordered by dragging within it; unpinned places can also drop onto group headers.
  func placeList(_ places: [String], pinned: Bool) -> some View {
    ForEach(places, id: \.self) { path in
      place(path, section: places, pinned: pinned)
        .dropDestination(for: String.self) { dropped, _ in
          dropTargetPath = nil
          guard let dragged = dropped.first else { return false }
          return local.places.reorder(dragged, to: path, in: places, pinnedSection: pinned)
        } isTargeted: { targeted in
          if targeted {
            dragAutoScroller?.notifyDragActivity()
            dropTargetPath = path
          } else if dropTargetPath == path {
            dropTargetPath = nil
          }
        }
        .overlay {
          if dropTargetPath == path {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
              .strokeBorder(Color.accentColor.opacity(0.8), lineWidth: 1.5)
              .allowsHitTesting(false)
          }
        }
    }
    .onMove { source, destination in
      local.places.update { $0.move(source, to: destination, in: places, pinnedSection: pinned) }
    }
  }

  @ViewBuilder
  func placeContextMenu(
    path: String, defaultTitle: String, displayTitle: String, isGitRepository: Bool, pinned: Bool
  ) -> some View {
    Button("Customize Appearance…", systemImage: "paintbrush") {
      requestAppearance(path: path, defaultTitle: defaultTitle)
    }
    if isGitRepository {
      Button("Repository Settings…", systemImage: "slider.horizontal.3") {
        requestRepositorySettings(path: path)
      }
    }
    Divider()
    if let notifications = workspace.notifications {
      WorkspaceScopeNotificationMenu(
        title: "Notifications",
        inheritLabel: "Inherit (Default)",
        current: notifications.settings.explicitRepoRule(for: path)
      ) { mode in
        notifications.setRepoRule(mode, for: path)
      }
      Divider()
    }
    PlaceActions(workspace: workspace, path: path, pinned: pinned)
    PlaceGroupMenu(workspace: workspace, path: path, editor: editor)
    Divider()
    removeButton(path: path, name: displayTitle)
  }

  func requestAppearance(path: String, defaultTitle: String) {
    editor.customizingAppearance = RepositoryAppearanceTarget(path: path, defaultTitle: defaultTitle)
  }

  func requestRepositorySettings(path: String) {
    editor.repositorySettings = RepositorySettingsTarget(initialRepositoryPath: path)
  }

  func removeButton(path: String, name: String) -> some View {
    Button("Remove from Workspace…", systemImage: "minus.circle", role: .destructive) {
      requestRemove(path: path, name: name)
    }
  }

  func requestRemove(path: String, name: String) {
    editor.removingPlace = PlaceGroupEditor.RemovablePlace(path: path, name: name)
  }

  func openWorktreeSheet(for repo: RepoEntry) {
    if let onNewWorktree {
      onNewWorktree(repo)
    } else {
      focusedWorktreeDraft = LocalWorktreeDraft(
        repo: repo,
        resolvedSettings: local.repositorySettings.resolved(for: repo.id)
      )
    }
  }
}
