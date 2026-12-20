import SwiftUI
import TamokProtocol

/// Sleek, unobtrusive filter bar at the top of the folder/worktree sidebar.
/// Stays quiet when `selection == .all` and offers 1-click filtering, live counts, and Clear Filter.
struct SidebarFilterBar: View {
  @Binding var selection: SidebarWorktreeFilter
  let counts: SidebarWorktreeFilterCounts

  @State private var hasLeadingOverflow = false
  @State private var hasTrailingOverflow = false

  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast

  private var solid: Bool {
    reduceTransparency || contrast == .increased
  }

  private var quickModes: [SidebarWorktreeFilter] {
    SidebarWorktreeFilter.activeModes.filter { counts.count(for: $0) > 0 }
  }

  var body: some View {
    HStack(spacing: 6) {
      SidebarFilterBarMenuPill(
        selection: $selection,
        counts: counts,
        colorScheme: colorScheme,
        solid: solid
      )
      if selection != .all {
        activeFilterBadge
        Spacer(minLength: 0)
        clearButton
      } else if !quickModes.isEmpty {
        quickChipsStrip
      } else {
        Spacer(minLength: 0)
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 5)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("sidebar.worktreeFilter.bar")
  }

  private var quickChipsStrip: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 4) {
        ForEach(quickModes) { mode in
          quickChip(mode)
        }
      }
      .padding(.vertical, 1)
      .padding(.trailing, hasTrailingOverflow ? 12 : 0)
    }
    .onScrollGeometryChange(for: ChipScrollOverflow.self) { geometry in
      let maxOffset = max(0, geometry.contentSize.width - geometry.containerSize.width)
      return ChipScrollOverflow(
        leading: geometry.contentOffset.x > 3,
        trailing: maxOffset - geometry.contentOffset.x > 3
      )
    } action: { _, overflow in
      hasLeadingOverflow = overflow.leading
      hasTrailingOverflow = overflow.trailing
    }
    .mask(chipScrollFadeMask)
  }

  private var chipScrollFadeMask: some View {
    HStack(spacing: 0) {
      if hasLeadingOverflow {
        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
          .frame(width: 10)
      }
      Rectangle().fill(.black)
      if hasTrailingOverflow {
        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
          .frame(width: 16)
      }
    }
  }

  private var activeFilterBadge: some View {
    let count = counts.count(for: selection)
    return HStack(spacing: 4) {
      if let dot = dotColor(for: selection) {
        Circle().fill(dot).frame(width: 6, height: 6).accessibilityHidden(true)
      }
      Text(verbatim: "\(count)")
        .font(.caption2.weight(.semibold).monospacedDigit())
        .foregroundStyle(.secondary)
    }
    .padding(.horizontal, 6)
    .padding(.vertical, 2)
    .background(WorkspaceChrome.selection.opacity(0.14), in: Capsule())
    .accessibilityLabel("\(count) matching \(count == 1 ? "worktree" : "worktrees")")
    .accessibilityIdentifier("sidebar.worktreeFilter.activeCount")
  }

  private var clearButton: some View {
    Button {
      selection = .all
    } label: {
      HStack(spacing: 3) {
        Image(systemName: "xmark.circle.fill")
          .font(.system(size: 10, weight: .medium))
        Text("Clear")
          .font(.caption2.weight(.medium))
      }
      .foregroundStyle(.secondary)
      .padding(.horizontal, 6)
      .padding(.vertical, 3)
      .background(Color.primary.opacity(solid ? 0.10 : 0.06), in: Capsule())
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .help("Clear worktree filter")
    .accessibilityLabel("Clear filter")
    .accessibilityIdentifier("sidebar.worktreeFilter.clear")
  }

  private func quickChip(_ mode: SidebarWorktreeFilter) -> some View {
    SidebarFilterQuickChip(
      mode: mode,
      count: counts.count(for: mode),
      dotColor: dotColor(for: mode),
      solid: solid
    ) {
      selection = mode
    }
  }

  private func dotColor(for mode: SidebarWorktreeFilter) -> Color? {
    switch mode {
    case .needsYou: CheckoutActivity.ember
    case .working: TabStatusMark.aurora
    case .idle: .secondary
    case .failingCI: .red
    case .merged: .purple
    case .openPR: .green
    case .active, .all: nil
    }
  }

  static func filterLabelColor(active: Bool, colorScheme: ColorScheme, solid: Bool) -> Color {
    if colorScheme == .light {
      return active ? Color(white: 0.10) : Color(white: 0.24)
    }
    return active ? Color(white: 0.96) : Color(white: solid ? 0.84 : 0.76)
  }

  static func pillStroke(active: Bool, solid: Bool, hovered: Bool = false) -> Color {
    if active {
      return WorkspaceChrome.selection.opacity(solid ? 0.65 : 0.45)
    }
    if hovered {
      return Color.primary.opacity(solid ? 0.30 : 0.20)
    }
    return Color.primary.opacity(solid ? 0.20 : 0.10)
  }

  @ViewBuilder
  static func pillFill(active: Bool, solid: Bool, hovered: Bool = false) -> some View {
    if active {
      Capsule().fill(WorkspaceChrome.selection.opacity(solid ? (hovered ? 0.30 : 0.24) : (hovered ? 0.22 : 0.16)))
    } else if hovered {
      Capsule().fill(Color.primary.opacity(solid ? 0.14 : 0.12))
    } else if solid {
      Capsule().fill(Color.primary.opacity(0.08))
    } else {
      Capsule().fill(.ultraThinMaterial)
    }
  }
}

private struct ChipScrollOverflow: Equatable {
  let leading: Bool
  let trailing: Bool
}

/// Slim active-filter status strip shown below the compact sidebar header only when a filter is active,
/// avoiding duplicating the header's filter picker while keeping one-click Clear always accessible.
struct SidebarActiveFilterStrip: View {
  @Binding var selection: SidebarWorktreeFilter
  let count: Int
  @State private var clearHovered = false

  private var dotColor: Color? {
    switch selection {
    case .needsYou: CheckoutActivity.ember
    case .working: TabStatusMark.aurora
    case .active: .green
    case .idle: .secondary
    case .failingCI: .red
    case .merged: .purple
    case .openPR: .green
    case .all: nil
    }
  }

  var body: some View {
    HStack(spacing: 6) {
      HStack(spacing: 5) {
        if let dotColor {
          Circle()
            .fill(dotColor)
            .frame(width: 6, height: 6)
            .accessibilityHidden(true)
        }
        Text(verbatim: selection.title)
          .font(.caption.weight(.medium))
          .foregroundStyle(.primary)
        Text(verbatim: "\(count)")
          .font(.caption2.weight(.semibold).monospacedDigit())
          .foregroundStyle(.secondary)
          .padding(.horizontal, 5)
          .padding(.vertical, 1)
          .background(Color.primary.opacity(0.08), in: Capsule())
          .accessibilityLabel("\(count) matching \(count == 1 ? "worktree" : "worktrees")")
          .accessibilityIdentifier("sidebar.worktreeFilter.activeCount")
      }
      Spacer(minLength: 4)
      Button {
        selection = .all
      } label: {
        HStack(spacing: 3) {
          Image(systemName: "xmark")
            .font(.system(size: 8.5, weight: .bold))
          Text("Clear")
            .font(.caption2.weight(.medium))
        }
        .foregroundStyle(clearHovered ? .primary : .secondary)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Color.primary.opacity(clearHovered ? 0.14 : 0.07), in: Capsule())
        .contentShape(Capsule())
      }
      .buttonStyle(.plain)
      .onHover { clearHovered = $0 }
      .help("Clear worktree filter")
      .accessibilityLabel("Clear filter")
      .accessibilityIdentifier("sidebar.worktreeFilter.clear")
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 4)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("sidebar.worktreeFilter.bar")
  }
}

/// Empty-state row shown inside the sidebar when an active `SidebarWorktreeFilter` matches no worktrees.
struct SidebarFilterEmptyState: View {
  let filter: SidebarWorktreeFilter
  var onClear: (() -> Void)?

  var body: some View {
    VStack(spacing: 8) {
      Image(systemName: filter.systemImage)
        .font(.title3)
        .foregroundStyle(.secondary)
      Text("No matching worktrees")
        .font(.subheadline.weight(.semibold))
      Text(verbatim: filter.emptyMessage)
        .font(.caption)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
      if let onClear {
        Button("Clear Filter", action: onClear)
          .buttonStyle(.bordered)
          .controlSize(.small)
          .accessibilityIdentifier("sidebar.worktreeFilter.emptyClear")
      }
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 20)
    .padding(.horizontal, 12)
    .listRowBackground(Color.clear)
    .listRowSeparator(.hidden)
    .selectionDisabled()
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("sidebar.worktreeFilter.empty")
  }
}

extension LocalRepositoryRows {
  @ViewBuilder
  func unfilteredSections(
    arranged: (pinned: [String], others: [String]),
    grouping: PlaceGrouping
  ) -> some View {
    if !arranged.pinned.isEmpty {
      Section("Pinned") {
        placeList(arranged.pinned, pinned: true)
      }
    }
    // The user's groups (TAM-186), each in the host's order, then This Mac's places in no group.
    ForEach(grouping.groups) { group in
      Section {
        if !editor.collapsed.contains(group.id) {
          placeList(group.places, pinned: false)
        }
      } header: {
        PlaceGroupHeader(workspace: workspace, group: group, editor: editor)
      }
    }
    Section {
      placeList(grouping.ungrouped, pinned: false)
    } header: {
      thisMacHeader
    }
  }

  func matchingWorktrees(in repo: RepoEntry, displayTitle: String, trees: [WorktreeEntry]) -> [WorktreeEntry] {
    let filterMatched = filter == .all ? trees : workspace.filteredWorktrees(in: repo, matching: filter)
    if searchQuery.isEmpty || searchQuery.matches(fields: [displayTitle, repo.name, repo.id]) {
      return filterMatched
    }
    return filterMatched.filter { tree in
      SidebarSearchMatcher.matchesWorktree(
        tree,
        repoTitle: displayTitle,
        tabTitles: local.searchTabTitles(in: tree.path),
        query: searchQuery
      )
    }
  }

  private func matchesSidebarFilters(_ path: String, tabTitles: [String: [String]]) -> Bool {
    if filter != .all, !workspace.placeMatchesFilter(path, in: local, filter: filter) {
      return false
    }
    guard !searchQuery.isEmpty else { return true }
    return workspace.placeMatchesQuery(path, in: local, tabTitles: tabTitles, query: searchQuery)
  }

  @ViewBuilder
  func filteredSections(
    arranged: (pinned: [String], others: [String]),
    grouping: PlaceGrouping
  ) -> some View {
    let tabTitles = searchQuery.isEmpty ? [:] : local.searchTabTitlesByFolder()
    let pinned = arranged.pinned.filter { matchesSidebarFilters($0, tabTitles: tabTitles) }
    let groups = grouping.groups.compactMap { group -> PlaceGrouping.Group? in
      let places = group.places.filter { matchesSidebarFilters($0, tabTitles: tabTitles) }
      return places.isEmpty ? nil : PlaceGrouping.Group(definition: group.definition, places: places)
    }
    let ungrouped = grouping.ungrouped.filter { matchesSidebarFilters($0, tabTitles: tabTitles) }

    if pinned.isEmpty, groups.isEmpty, ungrouped.isEmpty {
      if searchQuery.isEmpty {
        SidebarFilterEmptyState(filter: filter, onClear: onClearFilter)
      }
    } else {
      if !pinned.isEmpty {
        Section("Pinned") { placeList(pinned, pinned: true) }
      }
      ForEach(groups) { group in
        Section {
          if !editor.collapsed.contains(group.id) {
            placeList(group.places, pinned: false)
          }
        } header: {
          PlaceGroupHeader(workspace: workspace, group: group, editor: editor)
        }
      }
      if !ungrouped.isEmpty {
        Section { placeList(ungrouped, pinned: false) } header: { thisMacHeader }
      }
    }
  }

  private var thisMacHeader: some View {
    Text("This Mac")
      .dropDestination(for: String.self) { paths, _ in
        let places = paths.filter { workspace.group(of: $0) != nil }
        for place in places {
          editor.perform { try await workspace.moveToGroup(place, group: nil) }
        }
        return !places.isEmpty
      } isTargeted: { targeted in
        if targeted {
          dragAutoScroller?.notifyDragActivity()
        }
      }
  }
}
