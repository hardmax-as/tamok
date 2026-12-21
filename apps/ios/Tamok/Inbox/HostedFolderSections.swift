import SwiftUI
import TamokClient
import TamokProtocol

/// Each layout belongs to one host. Keep both the wire IDs and navigation keys when two
/// machines use the same folder path or session ID.
struct HostedFolderSection: Identifiable {
  let host: HostLink
  let definition: InboxGroupDefinition?
  let inbox: MergedInbox
  let folders: [InboxGroup]
  var localOrder: InboxReorderLayout?
  var id: String {
    "\(host.id)/groups/\(definition?.id.uuidString ?? "ungrouped")"
  }

  static func inboxSource(for host: HostLink, sort: InboxSort) -> HostInboxSource {
    var source = host.inboxSource
    if sort == .mostCPU || sort == .mostMemory {
      for session in source.sessions {
        source.resources[session.id] = host.store.resources.entry(for: session.id).usage
      }
    }
    return source
  }

  static func mergedInbox(hosts: [HostLink], sort: InboxSort) -> MergedInbox {
    InboxMerge.merge(hosts.map { inboxSource(for: $0, sort: sort) })
  }

  static func make(
    hosts: [HostLink],
    preferences: InboxPreferences,
    now: Date,
    query: String,
    activeOnly: Bool = false,
    order: InboxManualOrder = .init()
  ) -> [Self] {
    var named: [Self] = []
    var ungrouped: [Self] = []
    // A search or the Active filter hides host groups and sections it leaves empty.
    let narrowed = !query.isEmpty || activeOnly
    for host in hosts {
      let inbox = InboxMerge.merge([inboxSource(for: host, sort: preferences.sort)])
      let state = host.store.inboxGroups.layout
      let groups = Self.orderedGroups(InboxLayout.make(
        sessions: inbox.sessions,
        catalog: inbox.catalog,
        preferences: preferences,
        now: now,
        resources: inbox.resources
      ))
      if state.groups.isEmpty {
        let local = InboxReorderLayout(
          groups: groups,
          merged: inbox,
          order: order,
          query: query,
          activeOnly: activeOnly
        )
        if !narrowed || !local.groups.isEmpty {
          ungrouped.append(Self(host: host, definition: nil, inbox: inbox, folders: local.groups, localOrder: local))
        }
        continue
      }
      let matches = inbox.matchingGroups(groups, query: query, activeOnly: activeOnly)
      let buckets = partition(matches, inbox: inbox, state: state)
      for group in state.groups {
        let folders = buckets[group.id] ?? []
        if !narrowed || !folders.isEmpty {
          named.append(Self(host: host, definition: group, inbox: inbox, folders: folders))
        }
      }
      if !narrowed || buckets[nil] != nil {
        ungrouped.append(Self(host: host, definition: nil, inbox: inbox, folders: buckets[nil] ?? []))
      }
    }
    return named + ungrouped
  }

  private static func partition(
    _ matches: [InboxGroup], inbox: MergedInbox, state: InboxGroups
  ) -> [UUID?: [InboxGroup]] {
    var buckets: [UUID?: [InboxGroup]] = [:]
    for group in matches {
      if group.kind == .pinned {
        let pins = Dictionary(grouping: group.sessions) { row -> UUID? in
          guard let origin = inbox.origin(of: row.id) else { return nil }
          return state.groupID(for: origin.session, isPinned: true)
        }
        for (id, rows) in pins {
          var part = group
          part.sections[0].sessions = rows
          buckets[id, default: []].append(part)
        }
      } else if let repo = group.repo {
        buckets[state.folders[repo.id], default: []].append(group)
      } else if !group.idleEntries.isEmpty {
        for (id, entries) in Dictionary(grouping: group.idleEntries, by: { state.folders[$0.id] }) {
          var part = group
          part.idleEntries = entries
          buckets[id, default: []].append(part)
        }
      } else {
        buckets[nil, default: []].append(group)
      }
    }
    return buckets
  }
}

struct HostedFolderHeader: View {
  let title: String
  let tint: InboxGroupTint?
  let sessions: [SessionSummary]
  let collapsed: Bool
  let toggle: () -> Void

  private var waiting: Int {
    sessions.count {
      if case .needsYou = $0.state {
        return true
      }
      return false
    }
  }

  var body: some View {
    Button(action: toggle) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Image(systemName: collapsed ? "chevron.right" : "chevron.down")
          .font(.caption.weight(.semibold)).foregroundStyle(Palette.inkSecondary)
        if let tint {
          Circle().fill(tint.mark).frame(width: 7, height: 7).accessibilityHidden(true)
        }
        VStack(alignment: .leading, spacing: 3) {
          Text(verbatim: title).font(.hanken(.title2, weight: .bold))
          Text("\(waiting) waiting · \(sessions.count { $0.state == .working }) working")
            .font(.mono(.caption)).foregroundStyle(Palette.inkSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .multilineTextAlignment(.leading)
        Spacer(minLength: 0)
      }
      .padding(.vertical, 7).contentShape(.rect)
    }
    .buttonStyle(.plain).foregroundStyle(Palette.ink)
    .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
  }
}

extension InboxGroupTint {
  var mark: Color {
    switch self {
    case .slate: Palette.inkSecondary
    case .stone: Palette.inkTertiary
    case .sand: Palette.hairline
    }
  }
}

struct HostedFolderEditingBanner: View {
  let done: () -> Void

  var body: some View {
    HStack {
      Text("Drag a folder, pin or group onto a group heading.").font(.hanken(.footnote))
      Spacer()
      Button("Done", action: done).buttonStyle(.chip)
    }
  }
}

extension HostedFolderSection {
  static func orderedGroups(_ groups: [InboxGroup]) -> [InboxGroup] {
    SessionHierarchy.grouped(groups)
  }

  static func hasGroups(in hosts: [HostLink]) -> Bool {
    hosts.contains { !$0.store.inboxGroups.layout.groups.isEmpty }
  }

  static func supportsGroups(in hosts: [HostLink]) -> Bool {
    hosts.contains { $0.store.inboxGroups.liveID != nil }
  }

  /// Store deviations from each group's default, preserving choices for groups in the other views.
  static func toggledGroups(
    _ current: String, collapsed: Bool, in groups: [InboxGroup], sections: [HostedFolderSection]
  ) -> String {
    var toggled = StoredSet.decode(current)
    let defaults = sections.isEmpty ? groups.map { ($0.id, $0.collapsedByDefault) } : sections.flatMap { section in
      [(section.id, false)] + section.folders.map { (section.id + $0.id, $0.collapsedByDefault) }
    }
    for (id, byDefault) in defaults {
      if byDefault == collapsed {
        toggled.remove(id)
      } else {
        toggled.insert(id)
      }
    }
    return StoredSet.encode(toggled)
  }
}

struct HostedFolderSectionView<Content: View>: View {
  let section: HostedFolderSection
  let showsHost: Bool
  let collapsed: Bool
  let actions: FolderGroupActions
  let toggleCollapsed: () -> Void
  @ViewBuilder let content: () -> Content

  var body: some View {
    let title = section.definition?.name ?? "Ungrouped"
    VStack(alignment: .leading, spacing: 4) {
      HostedFolderHeader(
        title: showsHost ? "\(title) · \(section.host.name)" : title,
        tint: section.definition?.tint,
        sessions: section.folders.flatMap(\.sessions),
        collapsed: collapsed,
        toggle: toggleCollapsed
      )
      .accessibilityIdentifier("hosted-group-\(title)")
      .groupDropTarget(section.definition?.id, actions: actions)
      if !collapsed {
        content().padding(.leading, 12)
      }
    }
    .padding(.top, 12)
  }
}
