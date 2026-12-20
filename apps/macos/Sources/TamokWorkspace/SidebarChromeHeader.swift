import AppKit
import SwiftUI
import TamokClient

/// Hysteresis rules and fixed bar height for collapsing the sidebar browse & filter chrome into minimalist icons
/// while scrolled, without ever changing `.safeAreaBar(edge: .top)` height or `NSScrollView.contentInsets.top`.
nonisolated enum SidebarScrollCollapse {
  static let collapseThreshold: CGFloat = 44
  static let expandThreshold: CGFloat = 12
  /// Constant height shared by both the full segmented picker and the compact scrolled icon strip so the sidebar's
  /// safe-area inset never shifts mid-scroll.
  static let headerHeight: CGFloat = 38

  static func nextState(current: Bool, scrolledDistance: CGFloat) -> Bool {
    if current {
      return scrolledDistance > expandThreshold
    }
    return scrolledDistance > collapseThreshold
  }
}

/// Isolated `@Observable` scroll-collapse flag so crossing the sidebar scroll threshold only re-renders the 36 pt
/// header bar and never invalidates root `WorkspaceView`, `SessionSidebar`, or terminal panes.
@MainActor
@Observable
final class SidebarScrollCollapseState {
  var isCollapsed = false
}

/// Fixed-height `.safeAreaBar(edge: .top)` host that always shows the sleek compact icon header
/// (`SidebarCompactScrolledHeader`) without morphing or re-rendering mid-scroll.
struct SidebarScrollHeaderBar: View {
  let workspace: Workspace
  let scrollState: SidebarScrollCollapseState
  let broadcastActive: Bool
  @Binding var browseMode: InboxMode
  @Binding var worktreeFilter: SidebarWorktreeFilter
  let showFilter: Bool
  var isSearchPresented = false
  var onFocusSearch: (() -> Void)?

  var body: some View {
    SidebarCompactScrolledHeader(
      workspace: workspace,
      browseMode: $browseMode,
      worktreeFilter: $worktreeFilter,
      showFilter: showFilter,
      isSearchPresented: isSearchPresented,
      onFocusSearch: onFocusSearch
    )
    .opacity(broadcastActive ? 0.45 : 1)
    .allowsHitTesting(!broadcastActive)
    .frame(
      maxWidth: .infinity,
      minHeight: SidebarScrollCollapse.headerHeight,
      maxHeight: SidebarScrollCollapse.headerHeight,
      alignment: .leading
    )
  }
}

/// Positions `tamok_` in the sidebar titlebar row right beside the window's traffic-light buttons, saving a full row
/// of sidebar height while letting a click jump smoothly back to the top of the sidebar list.
struct SidebarTitlebarWordmark: View {
  let onScrollToTop: () -> Void
  @State private var leadingInset: CGFloat = 78
  @State private var topInset: CGFloat = 11
  @State private var hovered = false

  var body: some View {
    HStack(spacing: 0) {
      Button(action: onScrollToTop) {
        WorkspaceWordmark(size: 16)
          .padding(.horizontal, 6)
          .padding(.vertical, 3)
          .background(hovered ? Color.primary.opacity(0.08) : Color.clear, in: Capsule())
          .contentShape(Capsule())
          .animation(.easeOut(duration: 0.12), value: hovered)
      }
      .buttonStyle(.plain)
      .onHover { hovered = $0 }
      .help("Scroll sidebar to top")
      Spacer(minLength: 0)
    }
    .padding(.leading, leadingInset)
    .padding(.top, topInset)
    .background {
      TrafficLightAnchorProbe { leading, top in
        if abs(leadingInset - leading) > 0.5 {
          leadingInset = leading
        }
        if abs(topInset - top) > 0.5 {
          topInset = top
        }
      }
    }
    .ignoresSafeArea(edges: .top)
  }
}

/// Reads the live macOS traffic-light zoom button geometry so `tamok_` sits vertically aligned right beside it.
private struct TrafficLightAnchorProbe: NSViewRepresentable {
  let onUpdate: @MainActor (_ leading: CGFloat, _ top: CGFloat) -> Void

  func makeNSView(context _: Context) -> ProbeView {
    let view = ProbeView()
    view.onUpdate = onUpdate
    return view
  }

  func updateNSView(_ view: ProbeView, context _: Context) {
    view.onUpdate = onUpdate
  }

  final class ProbeView: NSView {
    var onUpdate: (@MainActor (CGFloat, CGFloat) -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var lastBoundsSize: CGSize = .zero
    private var measureScheduled = false

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      removeObservers()
      super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard let window else { return }
      let center = NotificationCenter.default
      let names: [NSNotification.Name] = [
        NSWindow.didResizeNotification,
        NSWindow.didEnterFullScreenNotification,
        NSWindow.didExitFullScreenNotification,
      ]
      observers = names.map { name in
        center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.scheduleMeasure() }
        }
      }
      scheduleMeasure()
    }

    override func layout() {
      super.layout()
      guard bounds.size != lastBoundsSize else { return }
      lastBoundsSize = bounds.size
      scheduleMeasure()
    }

    func scheduleMeasure() {
      guard !measureScheduled else { return }
      measureScheduled = true
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        measureScheduled = false
        measure()
      }
    }

    private func measure() {
      guard let window, let column = superview else { return }
      guard let zoom = window.standardWindowButton(.zoomButton), !zoom.isHidden, zoom.window === window else {
        onUpdate?(14, 11)
        return
      }
      let zoomInWindow = zoom.convert(zoom.bounds, to: nil)
      let zoomInColumn = column.convert(zoomInWindow, from: nil)
      let leading = max(14, zoomInColumn.maxX + 10)
      let visualMidY = column.isFlipped ? zoomInColumn.midY : (column.bounds.maxY - zoomInColumn.midY)
      // Align the ~24 pt wordmark pill vertically onto the traffic lights' exact center line.
      let top = max(4, (visualMidY - 12).rounded())
      onUpdate?(leading, top)
    }

    private func removeObservers() {
      for token in observers {
        NotificationCenter.default.removeObserver(token)
      }
      observers.removeAll()
    }
  }
}

/// Minimalist single-row icon strip shown at the top of the sidebar. Each control owns its own local hover
/// state so hovering never invalidates the header or recomputes worktree filter counts.
struct SidebarCompactScrolledHeader: View {
  let workspace: Workspace
  @Binding var browseMode: InboxMode
  @Binding var worktreeFilter: SidebarWorktreeFilter
  let showFilter: Bool
  var isSearchPresented = false
  var onFocusSearch: (() -> Void)?

  private var activeCount: Int {
    guard let local = workspace.local else { return 0 }
    return workspace.activeCheckoutCount(in: local)
  }

  private func lazyFilterCounts() -> SidebarWorktreeFilterCounts {
    guard let local = workspace.local else { return SidebarWorktreeFilterCounts(inputs: []) }
    return workspace.sidebarFilterCounts(in: local)
  }

  var body: some View {
    HStack(spacing: 6) {
      HStack(spacing: 2) {
        CompactModeIconButton(
          selected: browseMode == .folder,
          symbol: "folder.fill",
          title: "Repositories",
          id: "compact.repos"
        ) {
          browseMode = .folder
        }
        CompactModeIconButton(
          selected: browseMode == .status,
          symbol: "tray.fill",
          title: "Inbox",
          id: "compact.inbox"
        ) {
          browseMode = .status
        }
      }
      .padding(2)
      .background(Color.primary.opacity(0.08), in: Capsule())

      if browseMode == .folder, showFilter {
        Rectangle()
          .fill(Color.primary.opacity(0.14))
          .frame(width: 1, height: 14)
          .accessibilityHidden(true)

        CompactFilterMenuPill(
          selection: $worktreeFilter,
          lazyCounts: lazyFilterCounts
        )

        let count = activeCount
        if count > 0 || worktreeFilter == .active {
          CompactActiveFilterButton(
            activeCount: count,
            selected: worktreeFilter == .active
          ) {
            worktreeFilter = worktreeFilter == .active ? .all : .active
          }
        }
      }

      Spacer(minLength: 0)

      if let onFocusSearch {
        CompactSearchIconButton(active: isSearchPresented, action: onFocusSearch)
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("sidebar.compactHeader")
  }
}

private struct CompactModeIconButton: View {
  let selected: Bool
  let symbol: String
  let title: String
  let id: String
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: 4) {
        Image(systemName: symbol)
          .font(.system(size: 11, weight: .semibold))
        if isHovered {
          Text(verbatim: title)
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .fixedSize()
        }
      }
      .foregroundStyle(selected || isHovered ? .primary : .secondary)
      .padding(.horizontal, isHovered ? 8 : 0)
      .frame(minWidth: 26, minHeight: 20)
      .background(
        selected
          ? Color.primary.opacity(isHovered ? 0.22 : 0.16)
          : (isHovered ? Color.primary.opacity(0.12) : Color.clear),
        in: Capsule()
      )
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
    .help(title)
    .accessibilityLabel(title)
    .accessibilityIdentifier("sidebar.compactHeader.\(id)")
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

private struct CompactFilterMenuPill: View {
  @Binding var selection: SidebarWorktreeFilter
  let lazyCounts: () -> SidebarWorktreeFilterCounts
  @State private var isHovered = false

  var body: some View {
    let active = selection != .all
    SidebarFilterMenuButton(selection: $selection, lazyCounts: lazyCounts) {
      HStack(spacing: 3) {
        Image(systemName: "line.3.horizontal.decrease")
          .font(.system(size: 10.5, weight: .semibold))
        if active {
          Circle()
            .fill(WorkspaceChrome.selection)
            .frame(width: 5, height: 5)
            .accessibilityHidden(true)
        }
      }
      .foregroundStyle(active || isHovered ? .primary : .secondary)
      .frame(minWidth: 26, minHeight: 24)
      .padding(.horizontal, active ? 6 : 2)
      .background(
        active
          ? WorkspaceChrome.selection.opacity(isHovered ? 0.28 : 0.20)
          : (isHovered ? Color.primary.opacity(0.14) : Color.primary.opacity(0.07)),
        in: Capsule()
      )
      .contentShape(Capsule())
    }
    .fixedSize()
    .onHover { isHovered = $0 }
    .help(active ? "Filter: \(selection.title)" : "Filter worktrees")
    .accessibilityLabel("Filter worktrees")
    .accessibilityValue(selection.title)
  }
}

private struct CompactActiveFilterButton: View {
  let activeCount: Int
  let selected: Bool
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: 4) {
        Circle()
          .fill(Color.green)
          .frame(width: 6, height: 6)
          .accessibilityHidden(true)
        Text(verbatim: "\(activeCount)")
          .font(.caption2.weight(.semibold).monospacedDigit())
          .foregroundStyle(selected || isHovered ? .primary : .secondary)
      }
      .padding(.horizontal, 8)
      .frame(minHeight: 24)
      .background(
        selected
          ? WorkspaceChrome.selection.opacity(isHovered ? 0.28 : 0.20)
          : (isHovered ? Color.primary.opacity(0.14) : Color.primary.opacity(0.07)),
        in: Capsule()
      )
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
    .help(selected ? "Show all worktrees" : "Filter to active worktrees (\(activeCount))")
    .accessibilityLabel("Active worktrees, \(activeCount)")
  }
}

private struct CompactSearchIconButton: View {
  let active: Bool
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      Image(systemName: "magnifyingglass")
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(active || isHovered ? .primary : .secondary)
        .frame(width: 26, height: 24)
        .background(
          active
            ? WorkspaceChrome.selection.opacity(isHovered ? 0.28 : 0.20)
            : (isHovered ? Color.primary.opacity(0.14) : Color.primary.opacity(0.07)),
          in: Capsule()
        )
        .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
    .help(active ? "Hide sidebar search (Esc)" : "Search sidebar (⇧⌘L)")
    .accessibilityLabel(active ? "Hide sidebar search" : "Search sidebar")
    .accessibilityValue(active ? "Shown" : "Hidden")
    .accessibilityIdentifier("sidebar.compactHeader.search")
  }
}
