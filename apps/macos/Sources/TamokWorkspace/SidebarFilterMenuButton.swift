import AppKit
import SwiftUI

typealias SidebarFilterMenuAnchorView = AnchoredMenuAnchorView

/// Builds the native AppKit `NSMenu` for `SidebarWorktreeFilter` with live counts, icons, and Clear Filter.
enum SidebarFilterMenuBuilder {
  static func entries(
    selection: SidebarWorktreeFilter,
    counts: SidebarWorktreeFilterCounts,
    onSelect: @escaping (SidebarWorktreeFilter) -> Void
  ) -> [AnchoredMenuEntry] {
    var items: [AnchoredMenuEntry] = SidebarWorktreeFilter.allCases.map { mode in
      let count = counts.count(for: mode)
      let title = count > 0 || mode == .all ? "\(mode.title) (\(count))" : mode.title
      let symbol = selection == mode ? "checkmark" : mode.systemImage
      return .action(title: title, systemImage: symbol) {
        onSelect(mode)
      }
    }
    if selection != .all {
      items.append(.separator)
      items.append(.action(title: "Clear Filter", systemImage: "xmark.circle") {
        onSelect(.all)
      })
    }
    return items
  }

  static func makeMenu(
    selection: SidebarWorktreeFilter,
    counts: SidebarWorktreeFilterCounts,
    onSelect: @escaping (SidebarWorktreeFilter) -> Void
  ) -> (menu: NSMenu, target: AnchoredMenuTarget) {
    AnchoredMenuBuilder.makeMenu(
      title: "Filter worktrees",
      entries: entries(selection: selection, counts: counts, onSelect: onSelect)
    )
  }
}

/// Button that presents the sidebar filter `NSMenu` anchored directly below its own AppKit bounds.
/// Counts can be supplied lazily so hovering or re-rendering the trigger never computes full filter tallies until
/// click.
struct SidebarFilterMenuButton<Label: View>: View {
  @Binding var selection: SidebarWorktreeFilter
  let counts: () -> SidebarWorktreeFilterCounts
  @ViewBuilder let label: () -> Label

  init(
    selection: Binding<SidebarWorktreeFilter>,
    counts: SidebarWorktreeFilterCounts,
    @ViewBuilder label: @escaping () -> Label
  ) {
    _selection = selection
    self.counts = { counts }
    self.label = label
  }

  init(
    selection: Binding<SidebarWorktreeFilter>,
    lazyCounts: @escaping () -> SidebarWorktreeFilterCounts,
    @ViewBuilder label: @escaping () -> Label
  ) {
    _selection = selection
    counts = lazyCounts
    self.label = label
  }

  var body: some View {
    AnchoredMenuButton(
      title: "Filter worktrees",
      entries: {
        SidebarFilterMenuBuilder.entries(selection: selection, counts: counts()) { chosen in
          selection = chosen
        }
      },
      label: label
    )
  }
}

/// Isolated leaf view for the filter-bar menu pill so hover changes never invalidate sibling quick chips.
struct SidebarFilterBarMenuPill: View {
  @Binding var selection: SidebarWorktreeFilter
  let counts: SidebarWorktreeFilterCounts
  let colorScheme: ColorScheme
  let solid: Bool
  @State private var isHovered = false

  private var showsFilterLabel: Bool {
    selection != .all || isHovered
  }

  var body: some View {
    let active = selection != .all
    SidebarFilterMenuButton(selection: $selection, counts: counts) {
      HStack(spacing: showsFilterLabel ? 4 : 0) {
        Image(systemName: "line.3.horizontal.decrease")
          .font(.system(size: 10, weight: .semibold))
        if showsFilterLabel {
          Text(verbatim: selection == .all ? "Filter" : selection.title)
            .font(.caption.weight(.medium))
            .lineLimit(1)
          Image(systemName: "chevron.down")
            .font(.system(size: 8, weight: .semibold))
            .opacity(0.75)
        }
      }
      .frame(minHeight: 15)
      .foregroundStyle(SidebarFilterBar.filterLabelColor(active: active, colorScheme: colorScheme, solid: solid))
      .padding(.horizontal, showsFilterLabel ? 8 : 7)
      .padding(.vertical, 3)
      .background(SidebarFilterBar.pillFill(active: active, solid: solid, hovered: isHovered))
      .overlay(
        Capsule().stroke(SidebarFilterBar.pillStroke(active: active, solid: solid, hovered: isHovered), lineWidth: 0.75)
      )
      .contentShape(Capsule())
    }
    .fixedSize()
    .onHover { isHovered = $0 }
    .help("Filter worktrees by status or pull request")
    .accessibilityLabel("Filter worktrees")
    .accessibilityValue(selection.title)
    .accessibilityIdentifier("sidebar.worktreeFilter.menu")
  }
}

/// Isolated leaf view for a sidebar quick-filter chip with instant local hover feedback.
struct SidebarFilterQuickChip: View {
  let mode: SidebarWorktreeFilter
  let count: Int
  let dotColor: Color?
  let solid: Bool
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: 4) {
        if let dotColor {
          Circle().fill(dotColor).frame(width: 5, height: 5).accessibilityHidden(true)
        }
        Text(verbatim: mode.title)
          .font(.caption2.weight(.medium))
          .foregroundStyle(isHovered ? .primary : .secondary)
        Text(verbatim: "\(count)")
          .font(.caption2.weight(.semibold).monospacedDigit())
          .foregroundStyle(.primary.opacity(isHovered ? 0.95 : 0.8))
      }
      .padding(.horizontal, 7)
      .padding(.vertical, 3)
      .background(SidebarFilterBar.pillFill(active: false, solid: solid, hovered: isHovered))
      .overlay(
        Capsule().stroke(SidebarFilterBar.pillStroke(active: false, solid: solid, hovered: isHovered), lineWidth: 0.75)
      )
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
    .help("Show only \(mode.title) (\(count))")
    .accessibilityLabel("Filter by \(mode.title), \(count)")
    .accessibilityIdentifier("sidebar.worktreeFilter.chip.\(mode.rawValue)")
  }
}
