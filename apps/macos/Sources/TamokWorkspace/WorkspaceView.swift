import SwiftUI
import TamokClient
import TamokProtocol

struct WorkspaceView: View {
  @Environment(\.openWindow) private var openWindow
  @Environment(\.openSettings) private var openSettings
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorScheme) private var systemColorScheme
  @Environment(\.colorSchemeContrast) private var contrast

  /// Solid surfaces with Reduce Transparency or Increase Contrast.
  private var solid: Bool {
    reduceTransparency || contrast == .increased
  }

  let workspace: Workspace
  var appearance = WorkspaceAppearanceStore()
  var terminalPreferences = TerminalPreferencesStore()
  var openHostSetup: (() -> Void)?
  @SceneStorage("fixture.selectedSession") private var savedKey: String?
  @SceneStorage("workspace.readerLayout") private var savedLayout: String?
  @FocusState private var sidebarFocused: Bool
  @State private var modelsHost: WorkspaceHost?
  @State private var startingShell: WorkspaceHost?
  @State private var worktreeDraft: LocalWorktreeDraft?
  @State private var agentDraft: LocalAgentDraft?
  @State private var searching = false
  @State private var showingCommandPalette = false
  @State private var broadcast: WorkspaceBroadcast?
  @State private var addingHost = false
  @State private var browseMode: InboxMode = .folder
  @State private var worktreeFilter: SidebarWorktreeFilter = .all
  @State private var sidebarSearchPresented = false
  @State private var sidebarSearchFocusTrigger = 0
  @State private var sidebarScrollController = SidebarDragAutoScrollController()
  @State private var commandMonitor = CommandKeyMonitor()
  @State private var modalSheets = WorkspaceModalSheetState()
  var toolbarSettings: ToolbarCustomizationSettings = .shared

  var body: some View {
    let backdrop = appearance.resolvedBackdrop(for: systemColorScheme)
    let glassStyle = appearance.glassStyle
    VStack(spacing: 0) {
      NavigationSplitView {
        VStack(alignment: .leading, spacing: 0) {
          Group {
            if let broadcast {
              BroadcastSidebar(workspace: workspace, draft: broadcast) { self.broadcast = nil }
            } else {
              SessionSidebar(
                workspace: workspace,
                mode: browseMode,
                focused: $sidebarFocused,
                onNewWorktree: { repo in
                  let settings = workspace.local?.repositorySettings.resolved(for: repo.id) ?? .default
                  worktreeDraft = LocalWorktreeDraft(repo: repo, resolvedSettings: settings)
                },
                toolbarSettings: toolbarSettings,
                worktreeFilter: $worktreeFilter,
                dragAutoScroller: sidebarScrollController,
                isSearchPresented: $sidebarSearchPresented,
                focusSearchTrigger: sidebarSearchFocusTrigger,
                onOpenFullSearch: { searching = true }
              )
            }
          }
          .sidebarScrollEdge {
            SidebarScrollHeaderBar(
              workspace: workspace,
              scrollState: sidebarScrollController.collapseState,
              broadcastActive: broadcast != nil,
              browseMode: $browseMode,
              worktreeFilter: $worktreeFilter,
              showFilter: toolbarSettings.showSidebarWorktreeFilter,
              isSearchPresented: sidebarSearchPresented,
              onFocusSearch: {
                if sidebarSearchPresented {
                  sidebarSearchPresented = false
                } else {
                  sidebarSearchPresented = true
                  sidebarScrollController.scrollToTop()
                  sidebarSearchFocusTrigger += 1
                }
              }
            )
          }
          .overlay(alignment: .topLeading) {
            SidebarTitlebarWordmark { sidebarScrollController.scrollToTop() }
          }
          Divider()
          WorkspaceSidebarHostsView(
            workspace: workspace,
            hasBundledHost: openHostSetup != nil,
            onAddHost: { addingHost = true },
            onOpenModels: { modelsHost = $0 },
            onStartManagedShell: { startingShell = $0 }
          )
        }
        .background {
          WorkspaceChrome.sidebarSurface(backdrop: backdrop, style: glassStyle, reduceTransparency: solid)
            .ignoresSafeArea()
        }
        .navigationSplitViewColumnWidth(min: 255, ideal: 290)
      } detail: {
        HStack(spacing: 0) {
          WorkspaceReaders(
            workspace: workspace,
            inboxMode: browseMode == .status,
            onAddRemoteMac: { addingHost = true },
            onSwitchToRepositories: { browseMode = .folder }
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .overlay(alignment: .bottom) { WorkspaceVoiceOverlayPill(voice: workspace.voice) }
          if workspace.local != nil {
            WorkspaceInspectorHost(workspace: workspace, solid: solid, backdrop: backdrop, style: glassStyle)
          }
        }
        .overlay(alignment: .top) {
          if workspace.local != nil {
            WorkspaceDetailTopHairline(inspector: workspace.inspector)
          }
        }
        .background {
          WorkspaceChrome.mainSurface(backdrop: backdrop, style: glassStyle, reduceTransparency: solid)
            .ignoresSafeArea()
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
          workspace.inspector.updateAvailableDetailWidth(width)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)

      WorkspaceStatusBar(
        workspace: workspace,
        backdrop: backdrop,
        glassStyle: glassStyle,
        reduceTransparency: solid
      )
    }
    .environment(commandMonitor)
    .environment(appearance)
    .environment(terminalPreferences)
    .environment(modalSheets)
    .onChange(of: backdrop, initial: true) { syncTerminalTheme(backdrop: backdrop) }
    .onChange(of: appearance.terminalContrast, initial: true) { syncTerminalTheme(backdrop: backdrop) }
    .onChange(of: appearance.terminalFontSize, initial: true) { syncTerminalTheme(backdrop: backdrop) }
    .onChange(of: terminalPreferences.snapshot, initial: true) { syncTerminalTheme(backdrop: backdrop) }
    .onChange(of: solid, initial: true) { syncTerminalTheme(backdrop: backdrop) }
    .terminalTextSizeEqualsAlias(appearance: appearance)
    .workspaceKeyboardAliases(workspace: workspace, openCommandPalette: { showingCommandPalette = true })
    .containerBackground(
      solid ? AnyShapeStyle(WorkspaceChrome.solidWindowColor(for: backdrop)) : AnyShapeStyle(.thinMaterial),
      for: .window
    )
    .background(
      WorkspaceWindowSurface(
        reduceTransparency: solid,
        backdrop: backdrop,
        followsSystemAppearance: appearance.followsSystemAppearance
      )
    )
    .preferredColorScheme(appearance.preferredColorScheme)
    // The top bar is the surface below it: terminal glass over the terminals, sidebar glass over the sidebar (TAM-175).
    .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    .tint(WorkspaceChrome.selection)
    .toolbar { titleBarActions }
    .background(ReaderWindowPrivacy(workspace: workspace, modalSheets: modalSheets))
    .background(WorkspaceFocusView(workspace: workspace, readersVisible: broadcast == nil))
    .background {
      FocusedTabFollower(workspace: workspace, folderMode: browseMode == .folder, sidebarFocused: $sidebarFocused)
    }
    .focusedSceneValue(\.worktreeDraft, $worktreeDraft)
    .task { await workspace.local?.refresh() }
    .task(id: workspace.local?.agentDirectories) {
      if let directories = workspace.local?.agentDirectories {
        await QuickAgentCatalog.shared.load(directories: directories)
      }
    }
    .pullRequestStatusRefresh(workspace)
    .sheet(isPresented: $showingCommandPalette) {
      CommandPaletteView(
        items: commandPaletteItems,
        dynamicItems: { CommandPaletteDynamicItems.items(for: $0, workspace: workspace) },
        dismiss: { showingCommandPalette = false }
      )
    }
    .modifier(TamokRepoTrustSheetModifier(workspace: workspace))
    .sheet(isPresented: $searching) {
      SessionSearchView(hosts: workspace.hosts.compactMap { host in
        host.connection
          .map { SessionSearchHost(id: host.id, name: host.identity.name, connection: $0, store: host.store) }
      }, preferredHost: workspace.selection?.hostId, folder: workspace.folderContext) { key in
        searching = false
        browseMode = .status
        workspace.select(key)
      }
    }
    .sheet(isPresented: $addingHost) { AddHostView(workspace: workspace) }
    .sheet(item: $worktreeDraft) { draft in LocalWorktreeSheet(draft: draft, workspace: workspace) }
    .sheet(item: $agentDraft) { draft in LocalAgentSheet(draft: draft, workspace: workspace) }
    .modifier(RenameTabSheet(workspace: workspace))
    .modifier(CloseTabSheet(workspace: workspace))
    .modifier(ResumeConversationSheetModifier(workspace: workspace))
    .modifier(SupaCodeImportSheet(workspace: workspace))
    .modifier(SupaCodeContinueSheet(workspace: workspace))
    .focusedSceneValue(
      \.workspaceSceneActions,
      WorkspaceSceneActions(
        openCommandPalette: { showingCommandPalette = true },
        focusSidebarSearch: {
          sidebarSearchPresented = true
          sidebarScrollController.scrollToTop()
          sidebarSearchFocusTrigger += 1
        },
        toggleBroadcast: { toggleBroadcast() },
        isBroadcastActive: broadcast != nil
      )
    )
    .focusedSceneValue(
      \.readerWorkspace,
      modalSheets.readerWorkspace(
        workspace,
        blocked: broadcast != nil || searching || showingCommandPalette || addingHost || modelsHost != nil ||
          startingShell != nil || worktreeDraft != nil || agentDraft != nil
      )
    )
    .task {
      await workspace.start(restoring: savedLayout ?? savedKey)
      savedKey = nil
      savedLayout = nil
    }
    .sheet(item: $modelsHost) { host in
      WorkspaceLocalModels(host: host, workspace: workspace)
    }
    .sheet(item: $startingShell) { host in ManagedShellSheet(workspace: workspace, host: host) }
    .onChange(of: browseMode) { old, new in
      broadcast?.stopPending()
      broadcast = nil
      if new == .status {
        workspace.showPairedReaders()
      }
      if old == .status, new == .folder, let path = workspace.local?.folder {
        workspace.chooseFolder(path)
      }
    }
    .modifier(WorkspaceVoiceLifecycleModifier(voice: workspace.voice))
    .onAppear {
      commandMonitor.start()
      workspace.openDetachedWindow = { paneID in
        openWindow(id: DetachedTerminalWindowView.sceneID, value: paneID)
      }
      workspace.bringMainWindowToFront = {
        openWindow(id: "workspace")
      }
    }
    .onDisappear {
      commandMonitor.stop()
      workspace.hideReaders()
    }
  }
}

extension WorkspaceView {
  private func syncTerminalTheme(backdrop: WorkspaceBackdrop) {
    workspace.local?.applyTerminalTheme(
      backdrop: backdrop,
      contrast: appearance.terminalContrast,
      reduceTransparency: solid,
      fontSize: appearance.terminalFontSize,
      preferences: terminalPreferences.snapshot
    )
  }
}

private extension WorkspaceView {
  func toggleBroadcast() {
    if broadcast != nil {
      broadcast?.stopPending()
      broadcast = nil
    } else {
      broadcast = WorkspaceBroadcast()
    }
  }

  var commandPaletteItems: [CommandPaletteItem] {
    CommandPaletteCatalog.items(
      workspace: workspace,
      appearance: appearance,
      callbacks: CommandPaletteCatalog.Callbacks(
        newWorktree: { workspace.newWorktree { worktreeDraft = $0 } },
        openSearch: { searching = true },
        toggleBroadcast: { toggleBroadcast() },
        focusSidebarSearch: {
          sidebarSearchPresented = true
          sidebarScrollController.scrollToTop()
          sidebarSearchFocusTrigger += 1
        },
        openHostSetup: openHostSetup,
        openSettings: { openSettings() }
      )
    )
  }

  /// Compact actions beside the sidebar toggle, plus Open in at the trailing edge.
  /// The buttons that depend on the focused folder read it in their own bodies (`FocusedTabViews.swift`).
  @ToolbarContentBuilder var titleBarActions: some ToolbarContent {
    let folderMode = browseMode == .folder
    ToolbarItemGroup(placement: .navigation) {
      if let local = workspace.local {
        Button("Add Repository or Folder…", systemImage: "folder.badge.plus") { chooseWorkingFolder(workspace) }
          .help("Add Repository or Folder…")
        FolderToolbarButton(
          title: "New Worktree…", systemImage: "arrow.triangle.branch", identifier: "local.newWorktree",
          workspace: workspace, enabled: { folderMode && $0.folderContext != nil && local.selectedRepository != nil },
          action: {
            if let repo = local.selectedRepository {
              worktreeDraft = LocalWorktreeDraft(
                repo: repo,
                resolvedSettings: local.repositorySettings.resolved(for: repo.id)
              )
            }
          }
        )
        FolderToolbarButton(
          title: "New Agent…", systemImage: "terminal", identifier: "local.newAgent", workspace: workspace,
          enabled: { folderMode && $0.folderContext != nil && local.ready && local.canStart },
          action: { agentDraft = LocalAgentDraft(local: local) }
        )
      }
      Button("Search past sessions", systemImage: "magnifyingglass") { searching = true }
        .keyboardShortcut("f", modifiers: [.command, .shift])
        .accessibilityIdentifier("session-search-open")
      if toolbarSettings.showBroadcastButton {
        FocusedBroadcastToolbarButton(workspace: workspace, active: broadcast != nil) {
          toggleBroadcast()
        }
      }
      Menu("More Actions", systemImage: "ellipsis.circle") {
        if let local = workspace.local {
          Button("Refresh", systemImage: "arrow.clockwise") { Task { await local.refresh() } }
        }
        Button("Add Remote Mac…", systemImage: "network") { addingHost = true }
        if let openHostSetup {
          Button("Pair iPhone (QR)…", systemImage: "qrcode", action: openHostSetup)
          Button("Local Host Setup…", systemImage: "desktopcomputer", action: openHostSetup)
        }
      }
      .menuIndicator(.hidden)
      .help("Refresh, Add Remote Mac and Local Host Setup")
    }
    if let local = workspace.local {
      // Read `local.selectedRepository` instead of `workspace.contexts` so tab switches never invalidate
      // `WorkspaceView.body` (`WorkspaceUpdateTests`).
      let showStats = toolbarSettings.showRepoStats && folderMode && local.selectedRepository != nil
      let showAgents = toolbarSettings.showQuickAgentLaunchers
        && !QuickAgentCatalog.shared.visiblePrograms(settings: toolbarSettings).isEmpty
      if showStats {
        ToolbarItem(placement: .primaryAction) { FocusedRepoStatsPill(workspace: workspace) }
      }
      if showStats, showAgents {
        ToolbarSpacer(.fixed, placement: .primaryAction)
      }
      if showAgents {
        ToolbarItem(placement: .primaryAction) { FocusedQuickAgentLaunchers(workspace: workspace) }
      }
      if showStats || showAgents {
        ToolbarSpacer(.fixed, placement: .primaryAction)
      }
      ToolbarItem(placement: .primaryAction) { FocusedOpenInButton(workspace: workspace) }
      ToolbarSpacer(.fixed, placement: .primaryAction)
      ToolbarItem(placement: .primaryAction) { WorkspaceInspectorToolbar(inspector: workspace.inspector) }
    }
  }
}
