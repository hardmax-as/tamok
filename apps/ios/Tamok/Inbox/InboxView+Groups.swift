import SwiftUI
import TamokClient
import TamokProtocol

/// Inbox group rendering, manual reorder controls, and collapse helpers extracted from `InboxView`.
extension InboxView {
  func moveControls(_ layout: InboxReorderLayout) -> InboxMoveControls {
    InboxMoveControls(layout: layout) { source, target in
      var latest = InboxManualOrder(data: manualOrder)
      layout.move(source, to: target, in: &latest)
      manualOrder = latest.data
    }
  }

  func hostedSection(_ section: HostedFolderSection, now: Date) -> some View {
    let actions = FolderGroupActions(host: section.host, editor: groupEditor) { change in
      section.host.changeGroups(change) { groupError = $0 }
    }
    return HostedFolderSectionView(
      section: section,
      showsHost: hosts.count > 1,
      collapsed: StoredSet.decode(toggledGroups).contains(section.id),
      actions: actions,
      toggleCollapsed: { toggledGroups = StoredSet.toggled(section.id, in: toggledGroups) },
      content: {
        groups(
          section.folders, merged: section.inbox, now: now,
          moves: filtersToActive ? nil : section.localOrder.map(moveControls), actions: actions,
          prefix: section.id
        )
      }
    )
  }

  func groups(
    _ groups: [InboxGroup], merged: MergedInbox, now: Date, moves: InboxMoveControls? = nil,
    actions: FolderGroupActions? = nil, prefix: String = ""
  ) -> some View {
    let pinnedSet = StoredSet.decode(pinned)
    let toggled = StoredSet.decode(toggledGroups)
    return LazyVStack(alignment: .leading, spacing: 6) {
      ForEach(groups) { group in
        InboxGroupView(
          group: group,
          collapsed: InboxLayout.isCollapsed(
            id: prefix + group.id, collapsedByDefault: group.collapsedByDefault, toggled: toggled
          ),
          now: now,
          merged: merged,
          pinned: pinnedSet,
          openSession: { path.append($0) },
          onCloseTarget: { closing = $0 },
          openStart: { repoId in
            let catalog = Dictionary(uniqueKeysWithValues: merged.repoStartOrigins.keys.map { key in
              (key, StartDestination.choices(repoId: key, in: merged) { model.host(id: $0)?.client })
            })
            startDraft = StartSessionModel(catalog: catalog, catalogId: repoId)
          },
          toggleCollapsed: { toggledGroups = StoredSet.toggled(prefix + group.id, in: toggledGroups) },
          toggleFavourite: { favourites = StoredSet.toggled($0, in: favourites) },
          togglePin: { pinned = StoredSet.toggled($0, in: pinned) },
          showRowResources: displaysRowResources,
          moves: moves
        )
        .environment(\.folderGroupActions, actions)
      }
    }
    .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: mode)
    .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: filtersToActive)
  }

  /// The stored Active filter, paused while host groups are edited: editing needs the empty groups and idle
  /// folders as drop targets.
  var filtersToActive: Bool {
    activeOnly && groupEditor == nil
  }

  var preferences: InboxPreferences {
    InboxPreferences(
      mode: effectiveMode, sort: sort, pinned: StoredSet.decode(pinned), favourites: StoredSet.decode(favourites),
      activeOnly: filtersToActive
    )
  }

  func groupLayout(_ merged: MergedInbox, now: Date) -> [InboxGroup] {
    InboxLayout.make(
      sessions: merged.sessions, catalog: merged.catalog, preferences: preferences,
      now: now, hosts: merged.hosts, resources: merged.resources
    )
  }

  func setGroupsCollapsed(_ collapsed: Bool, merged: MergedInbox) {
    let (reordered, sections) = folderSnapshot(merged, now: Date())
    toggledGroups = HostedFolderSection.toggledGroups(
      toggledGroups, collapsed: collapsed, in: reordered.groups, sections: sections
    )
  }
}
