import AppKit
import SwiftUI
import TamokClient
import TamokProtocol

/// Unified bottom status bar for Tamok Workspace: local + paired usage limits, Keep Awake,
/// active terminal/agent resources & worktree cleanup, listening dev-server ports, and on-demand CLI tools.
struct WorkspaceStatusBar: View {
  let workspace: Workspace
  let backdrop: WorkspaceBackdrop
  let glassStyle: WorkspaceGlassStyle
  let reduceTransparency: Bool
  let settings: WorkspaceStatusBarSettings
  let externalKeepAwakeReader: @Sendable () -> [ExternalKeepAwakeBlocker]
  @State var localUsage: LocalUsageMetricsStore
  @State var keepAwake: HostKeepAwakeSettings
  @State var cliStore: CLIUpdateStore
  @State var localAssertion = LocalKeepAwakeAssertion()
  @State var externalKeepAwakeBlockers: [ExternalKeepAwakeBlocker] = []
  @State var referenceDate = Date()
  @State var showsUsage = false
  @State var showsKeepAwake = false
  @State var showsResources = false
  @State var showsPorts = false
  @State var showsCLI = false
  @State var refreshingUsage = false
  @State var hoveredPill: String?
  @Environment(\.locale) var locale
  @Environment(\.colorScheme) var scheme
  @Environment(\.colorSchemeContrast) var contrast
  @Environment(\.dynamicTypeSize) var typeSize

  init(
    workspace: Workspace,
    backdrop: WorkspaceBackdrop,
    glassStyle: WorkspaceGlassStyle = .subtleStep,
    reduceTransparency: Bool,
    settings: WorkspaceStatusBarSettings? = nil,
    localUsage: LocalUsageMetricsStore? = nil,
    keepAwake: HostKeepAwakeSettings? = nil,
    cliStore: CLIUpdateStore = CLIUpdateStore(),
    externalKeepAwakeReader: @escaping @Sendable () -> [ExternalKeepAwakeBlocker] = ExternalKeepAwakeReader.readActive
  ) {
    self.workspace = workspace
    self.backdrop = backdrop
    self.glassStyle = glassStyle
    self.reduceTransparency = reduceTransparency
    self.settings = settings ?? WorkspaceStatusBarSettings.shared(for: workspace.defaults ?? .standard)
    self.externalKeepAwakeReader = externalKeepAwakeReader
    _localUsage = State(initialValue: localUsage ?? LocalUsageMetricsStore(
      lastKnownDefaults: workspace.defaults ?? workspace.local?.defaults ?? .standard
    ))
    _keepAwake = State(initialValue: keepAwake ?? WorkspaceKeepAwake.makeSettings(for: workspace))
    _cliStore = State(initialValue: cliStore)
  }

  var solid: Bool {
    reduceTransparency || contrast == .increased
  }

  var usage: WorkspaceUsage {
    workspace.usage(at: referenceDate, localLimits: localUsage.limits)
  }

  var resources: WorkspaceResourceSummary {
    workspace.statusBarResourceSummary()
  }

  var detectedPorts: [WorkspaceDetectedPort] {
    workspace.statusBarDetectedPorts()
  }

  var hasHostManagedKeepAwake: Bool {
    !workspace.localHosts.isEmpty
  }

  var body: some View {
    if settings.showStatusBar {
      let currentUsage = usage
      let currentResources = resources
      let currentPorts = detectedPorts
      let isFlat = settings.barStyle == .hairlineFlat
      HStack(spacing: isFlat ? 4 : 6) {
        if settings.showUsageLimits {
          usagePill(currentUsage)
        }
        Spacer(minLength: 8)
        trailingPills(resources: currentResources, ports: currentPorts)
      }
      .font(typeSize.isAccessibilitySize ? .callout : .caption)
      .buttonStyle(.plain)
      .padding(.horizontal, 10)
      .padding(.vertical, isFlat ? 2 : 4)
      .frame(minHeight: isFlat ? 26 : 28)
      .background { barBackground }
      .overlay(alignment: .top) {
        WorkspaceChrome.statusBarHairline(for: backdrop, reduceTransparency: solid)
      }
      .contextMenu { statusBarContextMenu }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("statusBar.root")
      .task(id: settings.showUsageLimits) {
        await runUsageRefreshLoop()
      }
      .task(id: settings.showKeepAwake) {
        await runExternalKeepAwakeLoop()
      }
      .onChange(of: keepAwake.mode, initial: true) {
        syncLocalKeepAwakeAssertion(agentCount: currentResources.agentCount)
      }
      .onChange(of: currentResources.agentCount) {
        syncLocalKeepAwakeAssertion(agentCount: currentResources.agentCount)
      }
      .onChange(of: workspace.localHosts.compactMap(\.store.hostSettings?.keepAwakeMode)) {
        keepAwake.reload()
      }
      .onChange(of: hasHostManagedKeepAwake) {
        keepAwake.reload()
        syncLocalKeepAwakeAssertion(agentCount: currentResources.agentCount)
      }
      .onDisappear {
        localAssertion.sync(shouldHold: false)
      }
    }
  }

  private var barBackground: some View {
    WorkspaceChrome.statusBarSurface(
      backdrop: backdrop,
      style: glassStyle,
      barStyle: settings.barStyle,
      reduceTransparency: solid
    )
  }

  private func trailingPills(resources: WorkspaceResourceSummary, ports: [WorkspaceDetectedPort]) -> some View {
    let isFlat = settings.barStyle == .hairlineFlat
    let showPorts = settings.showListeningPorts && !ports.isEmpty
    let showVoice = workspace.voice.settings.enabled
    return HStack(spacing: isFlat ? 2 : 6) {
      if showVoice {
        WorkspaceVoiceStatusPill(voice: workspace.voice)
        if isFlat, showPorts || settings.showResources || settings.showKeepAwake || settings.showCLITools {
          hairlineDivider
        }
      }
      if showPorts {
        portsPill(ports)
      }
      if settings.showResources {
        if isFlat, showPorts {
          hairlineDivider
        }
        resourcesPill(resources)
      }
      if settings.showKeepAwake {
        if isFlat, showPorts || settings.showResources {
          hairlineDivider
        }
        keepAwakePill
      }
      if settings.showCLITools {
        if isFlat, showPorts || settings.showResources || settings.showKeepAwake {
          hairlineDivider
        }
        cliToolsPill
      }
    }
  }

  var hairlineDivider: some View {
    Rectangle()
      .fill(Color.primary.opacity(backdrop == .light ? 0.12 : 0.10))
      .frame(width: 1, height: 12)
      .padding(.horizontal, 2)
      .accessibilityHidden(true)
  }

  @ViewBuilder
  private var statusBarContextMenu: some View {
    Picker("Style", selection: Bindable(settings).barStyle) {
      ForEach(WorkspaceStatusBarStyle.allCases) { style in
        Text(verbatim: style.title).tag(style)
      }
    }
    Divider()
    Toggle("Usage Limits", isOn: Bindable(settings).showUsageLimits)
    Toggle("Keep Awake", isOn: Bindable(settings).showKeepAwake)
    Toggle("Resources & Cleanup", isOn: Bindable(settings).showResources)
    Toggle("Listening Ports", isOn: Bindable(settings).showListeningPorts)
    Toggle("CLI Tools", isOn: Bindable(settings).showCLITools)
    Divider()
    Button("Hide Status Bar") {
      settings.showStatusBar = false
    }
  }

  // MARK: - Actions

  private func runUsageRefreshLoop() async {
    guard settings.showUsageLimits, workspace.local != nil else { return }
    referenceDate = Date()
    await localUsage.refreshIfDue(now: referenceDate)
    while !Task.isCancelled {
      do {
        try await Task.sleep(for: .seconds(60))
      } catch {
        return
      }
      referenceDate = Date()
      await localUsage.refreshIfDue(now: referenceDate)
    }
  }

  func requestUsageRefresh() {
    guard !refreshingUsage else { return }
    refreshingUsage = true
    Task {
      defer { refreshingUsage = false }
      referenceDate = Date()
      if workspace.local != nil {
        await localUsage.refreshNow(now: referenceDate)
      }
      await workspace.refreshUsage()
      referenceDate = Date()
    }
  }

  func runCLIUpdateInTerminal(_ status: CLIToolStatus) {
    runCLICommandInTerminal(status.updateCommand)
  }

  func runCLICommandInTerminal(_ command: String) {
    guard let local = workspace.local, local.canStart else { return }
    let targetFolder = LocalRepositories.directoryExists(local.folder) ? local.folder : local.home.path
    guard let shell = local.start(in: targetFolder, script: command) else { return }
    showsCLI = false
    workspace.openLocalTab(shell)
  }

  func syncLocalKeepAwakeAssertion(agentCount: Int) {
    let shouldHold = WorkspaceKeepAwake.shouldHoldLocalAssertion(
      mode: keepAwake.mode,
      activeAgentCount: agentCount,
      hasHostManagedKeepAwake: hasHostManagedKeepAwake
    )
    localAssertion.sync(shouldHold: shouldHold)
  }

  private func runExternalKeepAwakeLoop() async {
    guard settings.showKeepAwake else {
      externalKeepAwakeBlockers = []
      return
    }
    await refreshExternalKeepAwake()
    while !Task.isCancelled {
      do {
        try await Task.sleep(for: .seconds(30))
      } catch {
        return
      }
      await refreshExternalKeepAwake()
    }
  }

  func refreshExternalKeepAwake() async {
    let reader = externalKeepAwakeReader
    let blockers = await Self.readExternalKeepAwake(using: reader)
    guard !Task.isCancelled else { return }
    if externalKeepAwakeBlockers != blockers {
      externalKeepAwakeBlockers = blockers
    }
  }

  @concurrent private static func readExternalKeepAwake(
    using reader: @escaping @Sendable () -> [ExternalKeepAwakeBlocker]
  ) async -> [ExternalKeepAwakeBlocker] {
    reader()
  }
}
