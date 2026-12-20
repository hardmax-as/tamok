import SwiftUI
import TamokClient
import TamokProtocol

/// Top-level repository or folder row with smooth hover quick actions (`⋯`, `+`) and optional disclosure chevron.
struct SidebarPlaceHeader: View {
  let path: String
  let title: String
  let kind: LocalSidebarLabel.Kind
  let repositoryPath: String?
  let tintColor: Color?
  let agents: [AgentIdentity.Mark]
  var workingAgents: Set<AgentIdentity.Mark> = []
  var needsYouAgents: Set<AgentIdentity.Mark> = []
  let selected: Bool
  let addHelp: String
  let addEnabled: Bool
  let isExpanded: Bool?
  let workspace: Workspace
  var resourcePaths: [String] = []
  let onSelect: () -> Void
  let onAdd: () -> Void
  let onToggleExpand: (() -> Void)?
  let menuEntries: () -> [AnchoredMenuEntry]
  @State private var hovered = false
  @State private var menuOpen = false

  private var actionsVisible: Bool {
    hovered || menuOpen
  }

  var body: some View {
    HStack(alignment: .center, spacing: 5) {
      LocalSidebarButton(
        title: title,
        kind: kind,
        repositoryPath: repositoryPath,
        tintColor: tintColor,
        agents: agents,
        workingAgents: workingAgents,
        needsYouAgents: needsYouAgents,
        installedMark: workspace.installedMark,
        fullName: LocalRepositoryRows.accessibleName(title, agents: agents),
        prefersDragInteraction: true,
        selected: selected,
        action: onSelect
      )
      .layoutPriority(1)
      // When a repository is expanded, its main checkout row owns `local.folder.<path>` so there are no duplicate IDs.
      .accessibilityIdentifier(isExpanded == true ? "local.repository." + path : "local.folder." + path)

      ZStack(alignment: .trailing) {
        HStack(spacing: 4) {
          WorkspaceScopeNotificationBadge(mode: workspace.notifications?.settings.explicitRepoRule(for: path))
          if !resourcePaths.isEmpty {
            SidebarMemoryBadge(workspace: workspace, paths: resourcePaths)
          }
        }
        .opacity(actionsVisible ? 0 : 1)
        .allowsHitTesting(!actionsVisible)
        .animation(.easeOut(duration: 0.12), value: actionsVisible)
        HStack(spacing: 2) {
          AnchoredMenuButton(
            title: "Actions for \(title)",
            entries: menuEntries,
            onOpenChange: { menuOpen = $0 },
            label: {
              Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
            }
          )
          .fixedSize()
          .help("More actions for \(title)")
          .accessibilityLabel("Actions for \(title)")
          .accessibilityIdentifier("local.placeMenu." + path)

          Button(action: onAdd) {
            Image(systemName: "plus")
              .font(.system(size: 11, weight: .semibold))
              .frame(width: 20, height: 20)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .disabled(!addEnabled)
          .help(addHelp)
          .accessibilityLabel(addHelp)
          .accessibilityIdentifier("local.placeAdd." + path)
        }
        .foregroundStyle(.secondary)
        .opacity(actionsVisible ? 1 : 0)
        .allowsHitTesting(actionsVisible)
        .animation(.easeOut(duration: 0.12), value: actionsVisible)
      }

      if let isExpanded, let onToggleExpand {
        Button(action: onToggleExpand) {
          Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 18, height: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isExpanded ? "Collapse \(title)" : "Expand \(title)")
        .accessibilityLabel(isExpanded ? "Collapse \(title)" : "Expand \(title)")
        .accessibilityIdentifier("local.placeToggle." + path)
      }
    }
    .help(path)
    .contentShape(Rectangle())
    .draggable(path) {
      LocalSidebarLabel(title: title, kind: kind, repositoryPath: repositoryPath, tintColor: tintColor)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
    .onHover { hovered = $0 }
  }
}

extension LocalRepositoryRows {
  func repositoryMenuEntries(repo: RepoEntry, displayTitle: String, pinned: Bool) -> [AnchoredMenuEntry] {
    var items: [AnchoredMenuEntry] = []
    if filter != .all, let onClearFilter {
      items.append(.action(title: "Clear Filter", systemImage: "xmark.circle", perform: onClearFilter))
      items.append(.separator)
    }
    items.append(.action(title: "New Worktree…", systemImage: "arrow.triangle.branch") {
      openWorktreeSheet(for: repo)
    })
    items.append(.separator)
    items.append(.action(title: "Customize Appearance…", systemImage: "paintbrush") {
      requestAppearance(path: repo.id, defaultTitle: repo.name)
    })
    items.append(.action(title: "Repository Settings…", systemImage: "slider.horizontal.3") {
      requestRepositorySettings(path: repo.id)
    })
    items.append(contentsOf: commonPlaceMenuEntries(path: repo.id, displayTitle: displayTitle, pinned: pinned))
    return items
  }

  func folderMenuEntries(
    path: String, defaultTitle: String, displayTitle: String, pinned: Bool, canStartTab: Bool
  ) -> [AnchoredMenuEntry] {
    var items: [AnchoredMenuEntry] = [
      .action(title: "New Terminal Tab", systemImage: "terminal", enabled: canStartTab) {
        workspace.newTerminal(in: path)
      },
      .separator,
      .action(title: "Customize Appearance…", systemImage: "paintbrush") {
        requestAppearance(path: path, defaultTitle: defaultTitle)
      },
    ]
    items.append(contentsOf: commonPlaceMenuEntries(path: path, displayTitle: displayTitle, pinned: pinned))
    return items
  }

  private func commonPlaceMenuEntries(path: String, displayTitle: String, pinned: Bool) -> [AnchoredMenuEntry] {
    var items: [AnchoredMenuEntry] = []
    if let notifications = workspace.notifications {
      items.append(.separator)
      items.append(WorkspaceScopeNotificationMenu.anchoredEntry(
        inheritLabel: "Inherit (Default)",
        current: notifications.settings.explicitRepoRule(for: path)
      ) { mode in
        notifications.setRepoRule(mode, for: path)
      })
    }
    items.append(contentsOf: [
      .separator,
      .action(title: pinned ? "Unpin" : "Pin to Top", systemImage: pinned ? "pin.slash" : "pin") {
        workspace.togglePin(path)
      },
      .separator,
      .action(title: "Move Up", systemImage: "arrow.up", enabled: workspace.canMovePlace(path, by: -1)) {
        workspace.movePlace(path, by: -1)
      },
      .action(title: "Move Down", systemImage: "arrow.down", enabled: workspace.canMovePlace(path, by: 1)) {
        workspace.movePlace(path, by: 1)
      },
    ])
    if workspace.groupsHost != nil {
      let current = workspace.group(of: path)
      var groupItems: [AnchoredMenuEntry] = (workspace.placeGroups?.groups ?? []).map { group in
        .action(title: group.name, checked: current == group.id) {
          editor.perform { try await workspace.moveToGroup(path, group: group.id) }
        }
      }
      groupItems.append(.separator)
      groupItems.append(.action(title: "New Group…") { editor.begin(.new(moving: path)) })
      if current != nil {
        groupItems.append(.action(title: "Remove from Group") {
          editor.perform { try await workspace.moveToGroup(path, group: nil) }
        })
      }
      items.append(.separator)
      items.append(.submenu(title: "Move to Group", items: groupItems))
    }
    items.append(.separator)
    items.append(.action(title: "Remove from Workspace…", systemImage: "minus.circle") {
      requestRemove(path: path, name: displayTitle)
    })
    return items
  }
}

/// A rounded highlight behind the row that is open in the main area.
struct SidebarSelection: View {
  static let defaultHorizontalInset: CGFloat = 6
  static let accentBarWidth: CGFloat = 3
  static let accentBarLeading: CGFloat = 3
  static let accentBarTrailingEdge: CGFloat = accentBarLeading + accentBarWidth

  let visible: Bool
  var horizontalInset: CGFloat = Self.defaultHorizontalInset
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    if visible {
      RoundedRectangle(cornerRadius: 6, style: .continuous)
        .fill(colorScheme == .light ? Color.black.opacity(0.09) : Color.white.opacity(0.11))
        .overlay(alignment: .leading) {
          Capsule()
            .fill(colorScheme == .light ? Color(white: 0.16) : Color(white: 0.94))
            .frame(width: Self.accentBarWidth)
            .padding(.vertical, 4)
            .padding(.leading, Self.accentBarLeading)
        }
        .padding(.horizontal, horizontalInset)
        .padding(.vertical, 1)
    }
  }
}
