import SwiftUI
import TamokClient
import TamokProtocol

/// The sidebar's list of folders and sessions. The rows compute their groups in their own body, and each paired
/// session's row reads the selection in its own, so a tab switch never groups the sessions again
/// (`WorkspaceUpdateTests`). Rows are buttons with a neutral highlight rather than native List selection, which
/// AppKit draws in the system accent (TAM-175). Up and down still move between paired sessions.
struct SessionSidebar: View {
  let workspace: Workspace
  let mode: InboxMode
  let focused: FocusState<Bool>.Binding
  var onNewWorktree: ((RepoEntry) -> Void)?
  var toolbarSettings: ToolbarCustomizationSettings = .shared
  @Binding var worktreeFilter: SidebarWorktreeFilter
  let dragAutoScroller: SidebarDragAutoScrollController
  @Binding var isSearchPresented: Bool
  var focusSearchTrigger = 0
  var onOpenFullSearch: (() -> Void)?
  @State private var groups = PlaceGroupEditor()
  @State private var searchText = ""
  @FocusState private var searchFieldFocused: Bool
  @State private var pastSessions = SidebarPastSessionSearchModel()
  @State private var resumeError: String?

  init(
    workspace: Workspace,
    mode: InboxMode,
    focused: FocusState<Bool>.Binding,
    onNewWorktree: ((RepoEntry) -> Void)? = nil,
    toolbarSettings: ToolbarCustomizationSettings = .shared,
    worktreeFilter: Binding<SidebarWorktreeFilter> = .constant(.all),
    dragAutoScroller: SidebarDragAutoScrollController = SidebarDragAutoScrollController(),
    isSearchPresented: Binding<Bool> = .constant(false),
    focusSearchTrigger: Int = 0,
    onOpenFullSearch: (() -> Void)? = nil
  ) {
    self.workspace = workspace
    self.mode = mode
    self.focused = focused
    self.onNewWorktree = onNewWorktree
    self.toolbarSettings = toolbarSettings
    _worktreeFilter = worktreeFilter
    self.dragAutoScroller = dragAutoScroller
    _isSearchPresented = isSearchPresented
    self.focusSearchTrigger = focusSearchTrigger
    self.onOpenFullSearch = onOpenFullSearch
  }

  private var activeWorktreeFilter: SidebarWorktreeFilter {
    mode == .folder && toolbarSettings.showSidebarWorktreeFilter ? worktreeFilter : .all
  }

  private var parsedQuery: SidebarSearchQuery {
    SidebarSearchQuery(searchText)
  }

  private var matchingOpenTabs: [SidebarSearchMatcher.OpenTabMatch] {
    workspace.matchingOpenTabs(for: parsedQuery)
  }

  private var matchingPastSessions: [ResumableConversation] {
    SidebarSearchMatcher.matchingPastConversations(pastSessions.conversations, query: parsedQuery)
  }

  private var hasAnySearchMatch: Bool {
    guard !parsedQuery.isEmpty else { return true }
    if !matchingOpenTabs.isEmpty || !matchingPastSessions.isEmpty {
      return true
    }
    if mode == .folder, let local = workspace.local,
       workspace.hasSidebarPlaceMatch(in: local, filter: activeWorktreeFilter, query: parsedQuery)
    {
      return true
    }
    return !workspace.filteredPairedGroups(in: mode, inbox: workspace.inbox, query: parsedQuery).isEmpty
  }

  var body: some View {
    let query = parsedQuery
    let openTabs = matchingOpenTabs
    let pastMatches = matchingPastSessions
    List {
      if isSearchPresented || !searchText.isEmpty {
        SidebarSearchBar(
          text: $searchText,
          focused: $searchFieldFocused,
          onFocusChange: { isFocused in
            if isFocused {
              triggerPastSessionScan()
            }
          },
          onDismiss: {
            searchText = ""
            searchFieldFocused = false
            isSearchPresented = false
          }
        )
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 2, trailing: 0))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .selectionDisabled()
      }

      if let resumeError {
        HStack(spacing: 6) {
          Text(verbatim: resumeError)
            .font(.caption2)
            .foregroundStyle(.red)
          Spacer(minLength: 4)
          Button {
            self.resumeError = nil
          } label: {
            Image(systemName: "xmark")
              .font(.system(size: 9, weight: .semibold))
              .foregroundStyle(.secondary)
          }
          .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 4, trailing: 0))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .selectionDisabled()
      }

      if mode == .folder, let local = workspace.local, toolbarSettings.showSidebarWorktreeFilter,
         worktreeFilter != .all
      {
        SidebarActiveFilterStrip(
          selection: $worktreeFilter,
          count: workspace.sidebarFilterCounts(in: local).count(for: worktreeFilter)
        )
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 2, trailing: 0))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .selectionDisabled()
      }

      if !query.isEmpty {
        SidebarSearchOpenTabsSection(workspace: workspace, matches: openTabs)
      }

      SessionSidebarRows(
        workspace: workspace,
        mode: mode,
        groups: groups,
        onNewWorktree: onNewWorktree,
        filter: activeWorktreeFilter,
        searchQuery: query,
        onClearFilter: { worktreeFilter = .all }
      )

      if !query.isEmpty {
        SidebarSearchPastSessionsSection(
          workspace: workspace,
          matches: pastMatches,
          loading: pastSessions.loading,
          onOpenFullSearch: onOpenFullSearch,
          onResumeError: { resumeError = $0 }
        )

        if !hasAnySearchMatch, !pastSessions.loading {
          SidebarSearchEmptyState(
            query: query.raw,
            onClear: { searchText = "" },
            onOpenFullSearch: onOpenFullSearch
          )
        }
      }
    }
    .modifier(PlaceGroupPrompts(workspace: workspace, editor: groups))
    .environment(\.sidebarDragAutoScroller, dragAutoScroller)
    .background(SidebarDragAutoScrollerView(controller: dragAutoScroller))
    .onChange(of: searchText) { _, newValue in
      resumeError = nil
      if !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        triggerPastSessionScan()
      }
    }
    .onChange(of: isSearchPresented) { _, presented in
      if presented {
        searchFieldFocused = true
        triggerPastSessionScan()
      } else {
        searchText = ""
        searchFieldFocused = false
      }
    }
    .onChange(of: focusSearchTrigger) { _, _ in
      if isSearchPresented {
        searchFieldFocused = true
        triggerPastSessionScan()
      }
    }
    .onDisappear {
      dragAutoScroller.stop()
      pastSessions.reset()
    }
    .scrollContentBackground(.hidden)
    .accessibilityLabel("Sessions")
    .focused(focused)
    .onKeyPress(keys: [.upArrow, .downArrow]) { press in
      guard !searchFieldFocused else { return .ignored }
      workspace.selectAdjacentSession(press.key == .upArrow ? .up : .down, in: mode)
      return .handled
    }
    .task(id: mode == .folder ? workspace.local?.repos : nil) {
      // Uncommitted counts follow edits made outside the workspace.
      guard mode == .folder, let local = workspace.local else { return }
      while !Task.isCancelled {
        await local.refreshChanges()
        try? await Task.sleep(for: .seconds(15))
      }
    }
    .task(id: workspace.local?.sessions.map(\.id)) {
      guard let local = workspace.local else { return }
      var sampledInitial = false
      while !Task.isCancelled {
        let visible = LocalTerminalTitle.defaultAppIsVisible()
        if visible || !sampledInitial {
          sampledInitial = true
          await local.refreshUnmountedLiveAgents()
          if Task.isCancelled {
            return
          }
          if visible {
            try? await Task.sleep(for: .seconds(8))
          } else {
            await ScreenPresence.untilVisible()
          }
        } else {
          await ScreenPresence.untilVisible()
        }
      }
    }
  }

  private func triggerPastSessionScan() {
    let home = workspace.local?.home ?? FileManager.default.homeDirectoryForCurrentUser
    pastSessions.loadIfNeeded(home: home)
  }
}

struct SessionSidebarRows: View {
  let workspace: Workspace
  let mode: InboxMode
  var groups = PlaceGroupEditor()
  var onNewWorktree: ((RepoEntry) -> Void)?
  var filter: SidebarWorktreeFilter = .all
  var searchQuery = SidebarSearchQuery("")
  var onClearFilter: (() -> Void)?
  @State private var snoozing: SidebarSnoozeTarget?
  @State private var handoffTarget: SessionHandoffSheetTarget?

  var body: some View {
    let inbox = workspace.inbox
    if mode == .folder, let local = workspace.local {
      LocalRepositoryRows(
        workspace: workspace,
        local: local,
        editor: groups,
        onNewWorktree: onNewWorktree,
        filter: filter,
        searchQuery: searchQuery,
        onClearFilter: onClearFilter
      )
      SSHWorktreesSidebarSection(workspace: workspace, searchQuery: searchQuery)
    }
    ForEach(workspace.filteredPairedGroups(in: mode, inbox: inbox, query: searchQuery)) { group in
      Section(group.title) {
        ForEach(group.sections) { section in
          if mode == .folder, let branch = section.title {
            Label(branch, systemImage: "arrow.triangle.branch")
              .font(.caption)
              .foregroundStyle(.secondary)
              .selectionDisabled()
          }
          ForEach(SessionTreeGrouping.order(section.sessions)) { entry in
            let row = entry.session
            if let key = HostSessionKey(row.id), let host = inbox.host(id: key.hostId) {
              SessionSidebarButton(
                workspace: workspace, key: key, title: VTSanitizer.plainText(row.title), hostName: host.name,
                state: row.state, parkingLabel: parkedLabel(row), hierarchyDepth: entry.depth
              )
              .contextMenu {
                SidebarParkActions(workspace: workspace, key: key) {
                  snoozing = SidebarSnoozeTarget(key: key, title: row.title)
                }
                if workspace.canHandOff(from: key.hostId) {
                  Divider()
                  Button {
                    if let coordinator = workspace.makeHandoffCoordinator(for: key) {
                      handoffTarget = SessionHandoffSheetTarget(coordinator: coordinator)
                    }
                  } label: {
                    Label("Hand Off to Another Host…", systemImage: "arrow.left.arrow.right")
                  }
                  .accessibilityIdentifier("handoff-action")
                }
              }
            }
          }
        }
      }
    }
    .sheet(item: $snoozing) { target in
      SnoozeTimePanel(title: target.title) { until in
        let connection = workspace.host(target.key.hostId)?.connection
        let id = target.key.sessionId
        Task { try? await connection?.park(sessionId: id, until: until) }
      }
    }
    .sheet(item: $handoffTarget) { target in
      SessionHandoffSheet(coordinator: target.coordinator)
    }
  }

  /// "Parked" or "Snoozed until …" while the row is in the Parked group (TAM-138).
  private func parkedLabel(_ row: SessionSummary) -> String? {
    let now = Date()
    guard let parking = row.parking, parking.hides(row.state, at: now) else { return nil }
    return ParkingLabel.text(parking, now: now)
  }
}

/// A paired session's row: a button that selects the session, with the neutral highlight local rows use and the
/// selected trait for VoiceOver. It reads the selection in its own body.
struct SessionSidebarButton: View {
  let workspace: Workspace
  let key: HostSessionKey
  let title: String
  let hostName: String
  let state: SessionState
  let parkingLabel: String?
  var hierarchyDepth: Int = 0

  var body: some View {
    let selected = workspace.selection == key
    let indent = SessionTreeGrouping.leadingIndent(for: hierarchyDepth)
    Button { workspace.select(key) } label: {
      rowLabel(indent: indent)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityIdentifier("session." + key.text)
    .listRowBackground(SidebarSelection(visible: selected))
    .selectionDisabled()
  }

  @ViewBuilder
  private func rowLabel(indent: CGFloat) -> some View {
    if hierarchyDepth > 0 {
      HStack(alignment: .firstTextBaseline, spacing: 5) {
        Text("↳")
          .font(.caption.monospaced())
          .foregroundStyle(.tertiary)
          .accessibilityHidden(true)
        SessionSidebarRow(
          workspace: workspace, key: key, title: title, hostName: hostName,
          state: state, parkingLabel: parkingLabel
        )
      }
      .padding(.leading, indent)
    } else {
      SessionSidebarRow(
        workspace: workspace, key: key, title: title, hostName: hostName,
        state: state, parkingLabel: parkingLabel
      )
    }
  }
}

extension Workspace {
  /// Up and down in the sidebar move between paired sessions in the order the sidebar lists them. Without a paired
  /// session selected, down starts at the first and up at the last.
  func selectAdjacentSession(_ direction: MoveCommandDirection, in mode: InboxMode) {
    let step = switch direction {
    case .up: -1
    case .down: 1
    default: 0
    }
    let inbox = inbox
    let keys = groups(in: mode, inbox: inbox)
      .flatMap { $0.sections.flatMap { SessionTreeGrouping.order($0.sessions).map(\.session) } }
      .compactMap { HostSessionKey($0.id) }.filter { inbox.host(id: $0.hostId) != nil }
    guard step != 0, !keys.isEmpty else { return }
    let next = if let current = selection.flatMap({ keys.firstIndex(of: $0) }) {
      min(max(current + step, 0), keys.count - 1)
    } else {
      step > 0 ? 0 : keys.count - 1
    }
    select(keys[next])
  }
}
