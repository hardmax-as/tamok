import SwiftUI
import TamokClient
import TamokProtocol

/// The home screen: every session on every paired machine (TAM-55), the ones that need you first.
struct InboxView: View {
  @Environment(AppModel.self) var model
  @Environment(PushCoordinator.self) private var push
  @AppStorage(InboxStorageKey.mode) var mode = InboxMode.status
  @AppStorage(InboxStorageKey.sort) var sort = InboxSort.defaultOrder
  @AppStorage(InboxStorageKey.pinned) var pinned = ""
  @AppStorage(InboxStorageKey.manualOrder) var manualOrder = Data()
  @AppStorage(InboxStorageKey.favourites) var favourites = ""
  @AppStorage(InboxStorageKey.toggledGroups) var toggledGroups = ""
  @AppStorage(InboxStorageKey.showRowResources) var showRowResources = false
  @AppStorage(InboxStorageKey.activeOnly) var activeOnly = false
  @Environment(\.accessibilityReduceMotion) var reduceMotion
  @Environment(\.scenePhase) private var scenePhase
  @State private var position = ScrollPosition(edge: .top)
  @State var query = ""
  @State private var showsSearchField = false
  @FocusState private var searchFocused: Bool
  @State private var searchBounds = CGRect.zero
  @State var path: [String] = []
  @State var startDraft: StartSessionModel?
  @State private var managesGroups = false
  @State var groupEditor: UUID?
  @State var groupError: String?
  @State private var showsSessionSearch = false
  @State private var showsBroadcast = false
  @State private var showsSettings = false
  @State private var showsConnections = false
  @State private var showsUsageDetails = false
  @State var closing: CloseTarget?
  @State private var toast: InboxToastMessage?
  @State private var pageWidth: CGFloat = 390
  @State private var headerScroll = InboxHeaderScroll()
  @State var scrollOrder: InboxScrollOrder?
  @State private var restoringSearchAccessibilityFocus = false
  @State private var searchFocusRequest: UUID?

  var hosts: [HostLink] {
    model.hosts
  }

  /// Rows from a machine that dropped are its last known state; with every machine down the list dims.
  private var anyLive: Bool {
    hosts.contains { $0.store.connection.isLive }
  }

  private var backdropPaused: Bool {
    reduceMotion || scenePhase != .active || !path.isEmpty
  }

  var body: some View {
    let merged = HostedFolderSection.mergedInbox(hosts: hosts, sort: sort)
    NavigationStack(path: $path) {
      content(merged)
        // Do not give the whole inbox a rectangular hit region: it interferes with context menus on clipped rows.
        .simultaneousGesture(
          SpatialTapGesture(coordinateSpace: .global).onEnded { tap in
            if searchFocused, !searchBounds.contains(tap.location) {
              searchFocused = false
            }
          },
          isEnabled: searchFocused
        )
        // The title string names the back button; a principal item supplies the compact wordmark.
        .navigationTitle("tamok")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar(searchable: !isEmpty(merged)) }
        .navigationDestination(for: String.self) { key in
          InboxSessionDestination(key: key) { title in
            path.removeAll()
            toast = InboxToastMessage(text: "Closed “\(title)”")
          }
        }
        .background { TamokdalBackdrop(width: pageWidth, paused: backdropPaused) }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
        .sheet(isPresented: $showsSettings) {
          SettingsView()
            .environment(model)
            .environment(push)
            .font(.hanken(.body))
            .tint(Palette.ink)
        }
    }
    .onChange(of: pinned, initial: true) {
      if let pruned = InboxManualOrder.prunedPins(in: manualOrder, keeping: pinned) {
        manualOrder = pruned
      }
    }
    // The presenter must stay outside the expanded header's scroll, opacity and hit-testing changes.
    .sheet(isPresented: $showsConnections) {
      InboxConnectionSheet(hosts: hosts, isDemo: model.isDemo, retryAll: model.retryAll)
    }
    .sheet(isPresented: $showsUsageDetails) { UsageDetailsSheet(limits: mergedLimits) }
    .sheet(item: $startDraft) { draft in
      StartSessionSheet(model: draft) { key in
        startDraft = nil
        path = [key.text]
      }
    }
    .inboxSessionSearchSheet(isPresented: $showsSessionSearch, hosts: hosts, initialQuery: query) { key in
      showsSessionSearch = false
      path = [key.text]
    }
    .sheet(isPresented: $showsBroadcast) { BroadcastView() }
    .inboxClosePresentation(target: $closing, toast: $toast) { model.host(id: $0)?.client }
    .folderGroupSheets(
      hosts: hosts, mode: $mode, managesGroups: $managesGroups, groupEditor: $groupEditor, groupError: $groupError
    )
    .modifier(InboxSurfaceRouting(path: $path) {
      showsSettings = false; showsConnections = false; showsUsageDetails = false
      showsBroadcast = false; showsSessionSearch = false; startDraft = nil; closing = nil
      managesGroups = false; groupEditor = nil; groupError = nil
    })
    .pushRouting(path: $path)
    .githubLookupsQuestion(hosts: hosts)
  }
}

extension InboxView {
  private var mergedLimits: UsageLimits? {
    UsageLimitsMerge.merged(hosts.map(\.store.usageLimits))
  }

  /// One notice at a time: with no machine in reach the connection goes first, and nothing moves while the user
  /// searches.
  private var visibleUpdateNotice: AppUpdateNotice? {
    let outOfReach = !hosts.isEmpty && hosts.allSatisfy { $0.pill(isDemo: model.isDemo).tone == .dropped }
    return outOfReach || showsSearchField || !query.isEmpty ? nil : model.updateNotice
  }

  private var canBroadcast: Bool {
    hosts.contains { host in
      host.store.liveID != nil && !host.store.writeGate.isClosed && host.store.sessions.values
        .contains { $0.broadcastRevision != nil }
    }
  }

  /// `searchable`: the field filters the list, so without one it is off.
  @ToolbarContentBuilder private func toolbar(searchable: Bool) -> some ToolbarContent {
    if canBroadcast {
      ToolbarItem(placement: .topBarLeading) {
        Button { showsBroadcast = true } label: {
          Label("Broadcast", systemImage: "paperplane")
        }
        .accessibilityIdentifier("broadcast-open")
      }
    }
    ToolbarItem(placement: .principal) {
      compactHeader
    }
    .sharedBackgroundVisibility(.hidden)
    ToolbarItem(placement: .topBarTrailing) {
      HStack(spacing: 4) {
        Button { toggleSearchField() } label: {
          Label("Search sessions", systemImage: "magnifyingglass")
        }
        .disabled(!searchable)
        .accessibilityIdentifier("inbox-search-toggle")
        Button { showsSettings = true } label: { Label("Settings", systemImage: "gearshape") }
          .accessibilityIdentifier("settings-button")
      }
    }
  }

  private var compactHeader: some View {
    // With Broadcast in the toolbar there is no room for another button: at large text sizes it spilled under the
    // trailing items, where it showed but took no taps. The toolbar's own magnifying glass brings the field back.
    let offersReveal = headerScroll.searchAboveViewport && !canBroadcast
    let reveal: (() -> Void)? = offersReveal ? { revealSearch() } : nil
    return InboxHeaderProgress(scroll: headerScroll) { progress in
      InboxHeaderBar(
        status: InboxHeaderStatus(connections: hosts.map { $0.pill(isDemo: model.isDemo) }),
        progress: progress,
        mode: effectiveModeBinding, showsGroupMenu: headerScroll.controlsAboveViewport,
        showsHostsMode: hosts.count > 1,
        scrollToTop: { withAnimation(reduceMotion ? nil : .snappy) { position.scrollTo(edge: .top) } },
        openConnections: { showsConnections = true },
        revealSearch: reveal,
        usageLevel: UsageStrip.worstLevel(limits: mergedLimits, now: .now),
        openUsage: { showsUsageDetails = true }
      )
    }
    // Reserve space on both sides for the native toolbar controls, including long machine names.
    .frame(maxWidth: max(0, pageWidth - (offersReveal ? 72 : 128)))
  }

  private func isEmpty(_ merged: MergedInbox) -> Bool {
    merged.sessions.isEmpty && query.isEmpty && (mode != .folder || !HostedFolderSection.hasGroups(in: hosts))
  }

  @ViewBuilder private func content(_ merged: MergedInbox) -> some View {
    if isEmpty(merged) {
      emptyInbox
    } else {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          pageTop()
          searchAndControls(merged: merged)
          PeriodicRefresh(interval: 30, active: scenePhase == .active && path.isEmpty) {
            folderContent(merged: merged, now: $0)
          }
        }
        .padding(.horizontal, 16)
        .padding(.top, 2)
        .padding(.bottom, 24)
        .coordinateSpace(name: "inbox-content")
      }
      .scrollDismissesKeyboard(.interactively)
      .scrollPosition($position)
      .trackHeaderOffset(headerScroll)
      .onScrollPhaseChange { previous, phase in
        let now = Date()
        let layout = scrollOrder?.layout(inbox: merged, preferences: preferences, now: now) ?? groupLayout(
          merged,
          now: now
        )
        scrollChanged(from: previous, to: phase, layout: layout, inbox: merged, now: now)
      }
      .onDisappear { scrollOrder = nil }
      .accessibilityIdentifier("inbox")
      .refreshable { await model.refreshAll() }
      .environment(headerScroll)
      .environment(\.inboxSearchFocusRequest, searchFocusRequest)
      .onChange(of: headerScroll.searchAboveViewport) { _, above in restoreSearchFocus(above: above) }
    }
  }

  /// `activeOnly` false ignores the Active filter (Collapse all and Expand all reach the groups it hides).
  func folderSnapshot(
    _ merged: MergedInbox, now: Date, activeOnly: Bool? = nil
  ) -> (InboxReorderLayout, [HostedFolderSection]) {
    let activeOnly = activeOnly ?? filtersToActive
    let layout = scrollOrder?.layout(inbox: merged, preferences: preferences, now: now) ?? groupLayout(merged, now: now)
    let order = InboxManualOrder(data: manualOrder)
    // While a drag scrolls, rows keep the activity they had when it began, like their positions.
    let reordered = InboxReorderLayout(
      groups: layout, merged: merged, order: order, query: query, activeOnly: activeOnly,
      isActive: scrollOrder?.wasActive ?? InboxActivity.isActive
    )
    let sections = mode == .folder && HostedFolderSection.hasGroups(in: hosts) ? HostedFolderSection.make(
      hosts: hosts, preferences: preferences, now: now, query: query, activeOnly: activeOnly, order: order
    ) : []
    return (reordered, sections)
  }

  var effectiveMode: InboxMode {
    (hosts.count <= 1 && mode == .machine) ? .status : mode
  }

  private var effectiveModeBinding: Binding<InboxMode> {
    Binding(get: { effectiveMode }, set: { mode = $0 })
  }

  var displaysRowResources: Bool {
    showRowResources || sort == .mostCPU || sort == .mostMemory
  }

  @ViewBuilder private func searchAndControls(merged: MergedInbox) -> some View {
    if showsSearchField || !query.isEmpty {
      HStack(spacing: 6) {
        InboxSearchField(query: $query, focused: $searchFocused)
          .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { searchBounds = $0 }
        if anyLive {
          InboxSearchHistoryButton { showsSessionSearch = true }
        }
        Button("Done") { closeSearchField() }
          .font(.hanken(.footnote, weight: .semibold))
          .foregroundStyle(Palette.inkSecondary)
          .accessibilityIdentifier("inbox-search-close")
      }
      .padding(.bottom, 4)
      .transition(.opacity.combined(with: .move(edge: .top)))
    }
    InboxControls(
      mode: effectiveModeBinding, sort: $sort,
      showsHostsMode: hosts.count > 1,
      showRowResources: $showRowResources,
      collapseAll: { setGroupsCollapsed(true, merged: merged) },
      expandAll: { setGroupsCollapsed(false, merged: merged) },
      manageGroups: effectiveMode == .folder && HostedFolderSection
        .supportsGroups(in: hosts) ? { managesGroups = true } : nil,
      activeFilter: groupEditor == nil ? ($activeOnly, InboxActivity.count(in: merged.sessions)) : nil
    )
    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("inbox-content")).maxY } action: {
      headerScroll.measuredControls(bottom: $0)
    }
    .padding(.top, 2)
  }

  @ViewBuilder private func folderContent(merged: MergedInbox, now: Date) -> some View {
    let (reordered, sections) = folderSnapshot(merged, now: now)
    if !sections.isEmpty {
      if groupEditor != nil {
        HostedFolderEditingBanner { groupEditor = nil }
      }
      ForEach(sections) { section in hostedSection(section, now: now) }
    } else if reordered.groups.isEmpty, filtersToActive {
      InboxActiveEmptyState(searching: !query.isEmpty) { activeOnly = false }
    } else if reordered.groups.isEmpty {
      ContentUnavailableView("No matching sessions", systemImage: "magnifyingglass")
        .accessibilityIdentifier("inbox-search-empty")
    } else {
      groups(reordered.groups, merged: merged, now: now, moves: moveControls(reordered))
        .opacity(anyLive ? 1 : 0.5)
    }
  }

  private func restoreSearchFocus(above: Bool) {
    guard !above, restoringSearchAccessibilityFocus else { return }
    restoringSearchAccessibilityFocus = false
    searchFocusRequest = UUID()
  }

  /// Closes an empty search field that is on screen. One that has scrolled away comes back instead.
  private func toggleSearchField() {
    if showsSearchField, query.isEmpty, !headerScroll.searchAboveViewport {
      closeSearchField()
    } else {
      revealSearch()
    }
  }

  private func closeSearchField() {
    query = ""
    searchFocused = false
    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { showsSearchField = false }
    headerScroll.measuredSearch(bottom: nil)
  }

  private func revealSearch() {
    restoringSearchAccessibilityFocus = true
    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { showsSearchField = true }
    position.scrollTo(edge: .top)
    searchFocused = true
  }

  private var emptyInbox: some View {
    ScrollView {
      InboxEmptyPage(
        hosts: hosts, openHistory: { showsSessionSearch = true },
        manageGroups: HostedFolderSection.supportsGroups(in: hosts) ? { mode = .folder; managesGroups = true } : nil,
        top: { pageTop(compact: true) }
      )
    }
    .onAppear { headerScroll.measuredControls(bottom: nil); headerScroll.measuredSearch(bottom: nil) }
    .scrollPosition($position).trackHeaderOffset(headerScroll).refreshable { await model.refreshAll() }
  }

  private func scrollChanged(
    from previous: ScrollPhase, to phase: ScrollPhase, layout: [InboxGroup], inbox: MergedInbox, now: Date
  ) {
    if previous == .interacting {
      searchFocused = false
    }
    if phase == .interacting, scrollOrder == nil {
      restoringSearchAccessibilityFocus = false
      scrollOrder = InboxScrollOrder(groups: layout, inbox: inbox, preferences: preferences, now: now)
    } else if phase == .idle, scrollOrder != nil {
      scrollOrder = nil
    }
  }

  /// The wordmark, the machines and the pulse bar, at the same place with and without sessions.
  @ViewBuilder private func pageTop(compact: Bool = false) -> some View {
    expandedHeader(compact: compact)
    if let notice = visibleUpdateNotice {
      AppUpdateLine(notice: notice) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { model.updates.dismiss() }
      }
      .padding(.bottom, 6)
      .transition(.opacity)
    }
    CockpitPulseBar(
      limits: mergedLimits, hosts: hosts,
      active: scenePhase == .active && path.isEmpty, paused: backdropPaused
    ) {
      showsUsageDetails = true
    }
    .padding(.bottom, 6)
    .opacity(anyLive ? 1 : 0.65)
  }

  private func expandedHeader(compact: Bool) -> some View {
    InboxHeaderProgress(scroll: headerScroll) { progress in
      InboxExpandedHeader(progress: progress) {
        ConnectionPills(hosts: hosts, isDemo: model.isDemo, showsDetails: $showsConnections, compact: compact)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerScroll.measured(height: $0) }
  }
}
