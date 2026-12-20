import AppKit
import SwiftUI
import TamokClient

@main
struct TamokWorkspaceApp: App {
  private let announcements: AnnouncementHistory
  private let isFixtures: Bool
  private let isDisposable: Bool
  @State private var appearance: WorkspaceAppearanceStore
  @State private var terminalPreferences: TerminalPreferencesStore
  @State private var njunis: NjunisIntegrationModel
  @State private var showsOnboarding: Bool
  @State private var showsNotes = false
  @State private var showsHostSetup = false
  @State private var autoShowHostQR = false
  @State private var showsFeedback = false
  @State private var showsSettingsFeedback = false
  @State private var workspace: Workspace
  @NSApplicationDelegateAdaptor private var lifecycle: WorkspaceLifecycle

  init() {
    // Before any terminal view exists; see TerminalRenderer.
    TerminalRenderer.applyDisplayLink()
    let isFixtures = CommandLine.arguments.contains("--fixtures")
    let isDisposable = ProcessInfo.processInfo.environment["TAMOK_DISPOSABLE_WORKSPACE"] != nil
    self.isFixtures = isFixtures
    self.isDisposable = isDisposable
    let initial = isFixtures
      ? Workspace(fixtures: Workspace.fixtures, defaults: .standard) : Self.pairedWorkspace()
    WorkspaceCrashReporting.startIfEnabled(
      defaults: initial.defaults ?? .standard,
      isFixtures: isFixtures,
      isDisposable: isDisposable
    )
    _workspace = State(initialValue: initial)
    let previousLayout = ["workspace.pairedLayout", "workspace.fixtureLayout"].contains { key in
      initial.defaults?.object(forKey: key) != nil || initial.defaults?.object(forKey: key + ".contexts") != nil
    }
    let appearanceStore = WorkspaceAppearanceStore(
      defaults: initial.defaults,
      returningUser: previousLayout || isFixtures || isDisposable
    )
    _appearance = State(initialValue: appearanceStore)
    _terminalPreferences = State(initialValue: TerminalPreferencesStore(defaults: initial.defaults))
    _njunis = State(initialValue: NjunisIntegrationModel(
      defaults: initial.defaults,
      helper: (isFixtures || isDisposable) ? nil : NjunisIntegrationModel.resolveHostBinary(),
      dataDirectory: BundledHostInstallation.current?.dataDirectory
    ))
    _showsOnboarding = State(initialValue: appearanceStore.shouldPresentOnboarding)
    announcements = AnnouncementHistory(defaults: initial.defaults, returningUser: previousLayout)
    // The single workspace window owns its reader tabs and their menu shortcuts.
    NSWindow.allowsAutomaticWindowTabbing = false
    _ = WorkspaceUpdates.shared
    // After an update, the host job may still run the replaced app's helper.
    if let installation = BundledHostInstallation.running {
      Task { _ = await installation.restartIfOutdated() }
    }
  }

  static func pairedWorkspace(
    disposableID: String? = ProcessInfo.processInfo.environment["TAMOK_DISPOSABLE_WORKSPACE"]
  ) -> Workspace {
    // A disposable launch must never fall back to the user's Keychain or preferences.
    if let id = disposableID {
      #if DEBUG || TAMOK_KEYBOARD_FIXTURE
        return disposableWorkspace(id)
      #else
        return Workspace()
      #endif
    }
    #if TAMOK_KEYBOARD_FIXTURE
      return Workspace()
    #else
      return Workspace(
        records: WorkspaceKeychain(), defaults: .standard, local: LocalWorkspace(defaults: .standard),
        pullRequests: WorktreePullRequests(lookup: GhPullRequestLookup.installed()),
        inspector: WorkspaceInspector(
          defaults: .standard,
          pullRequestDetails: PullRequestDetailStore(lookup: GhPullRequestDetailLookup.installed())
        )
      )
    #endif
  }

  #if DEBUG || TAMOK_KEYBOARD_FIXTURE
    static func disposableWorkspace(_ id: String) -> Workspace {
      guard UUID(uuidString: id) != nil, let defaults = UserDefaults(suiteName: "local.tamok.test." + id) else {
        return Workspace()
      }
      let directory = FileManager.default.temporaryDirectory.appending(path: id)
      let home = URL(filePath: LocalRepositories.resolvedPath(directory.path))
      return Workspace(
        records: WorkspaceKeychain(disposablePath: home.appending(path: "hosts.keychain").path),
        defaults: defaults, local: LocalWorkspace(
          defaults: defaults, home: home, agentDirectories: [
            home.appending(path: ".local/bin").path,
            "/usr/bin",
            "/bin",
          ]
        )
      )
    }
  #endif

  var body: some Scene {
    Window("Tamok Workspace", id: "workspace") {
      let toolbarSettings = ToolbarCustomizationSettings.shared(for: workspace.defaults ?? .standard)
      WorkspaceView(
        workspace: workspace,
        appearance: appearance,
        terminalPreferences: terminalPreferences,
        openHostSetup: BundledHostInstallation.current == nil ? nil : {
          autoShowHostQR = true
          showsHostSetup = true
        },
        toolbarSettings: toolbarSettings
      )
      .safeAreaInset(edge: .bottom) {
        if let updates = WorkspaceUpdates.shared {
          UpdateReminder(updates: updates)
        }
      }
      .featureAnnouncements(announcements, ready: !showsHostSetup && !showsNotes && !showsOnboarding && !showsFeedback)
      .sheet(isPresented: $showsOnboarding) {
        WorkspaceOnboardingSheet(
          appearance: appearance,
          njunis: (isFixtures || isDisposable) ? nil : njunis,
          onPairPhone: BundledHostInstallation.current == nil ? nil : {
            autoShowHostQR = true
            showsHostSetup = true
          }
        ) { showsOnboarding = false }
      }
      .sheet(isPresented: $showsNotes) {
        FeatureAnnouncementSheet(pages: announcements.pages, didDisplay: announcements.didDisplay)
      }
      .sheet(isPresented: $showsFeedback) {
        WorkspaceFeedbackSheet(diagnostics: WorkspaceFeedbackDiagnostics.collect(workspace: workspace))
      }
      .onAppear {
        lifecycle.local = workspace.local
        lifecycle.workspace = workspace
        startNotifications()
      }
      .task {
        try? await Task.sleep(for: .seconds(3))
        guard !Task.isCancelled else { return }
        WorkspaceMemoryRelief.reclaimIdlePages()
      }
      .sheet(isPresented: $showsHostSetup) {
        if let installation = BundledHostInstallation.current {
          HostSetupView(installation: installation, autoShowQR: autoShowHostQR)
        }
      }
      .environment(\.locale, WorkspaceLocale.english)
    }
    .commands {
      CommandGroup(after: .appInfo) {
        Button("What’s New in Tamok…") { showsNotes = true }
          .disabled(announcements.pages.isEmpty)
        let updates = WorkspaceUpdates.shared
        Button(updates == nil ? "Check for Updates… (Unconfigured build)" : "Check for Updates…") {
          updates?.checkForUpdates()
        }
        .disabled(updates == nil)
        OpenSourceLicensesButton()
      }
      CommandGroup(after: .appSettings) {
        Button("Welcome & Appearance…") { showsOnboarding = true }
        if BundledHostInstallation.current != nil {
          Button("Pair iPhone (QR)…") {
            autoShowHostQR = true
            showsHostSetup = true
          }
          Button("Local Host Setup…") {
            autoShowHostQR = false
            showsHostSetup = true
          }
        }
      }
      CommandGroup(replacing: .help) {
        Button("Tamok Documentation") { openHelpURL("https://tamok.dev/docs") }
        Button("Keyboard Shortcuts & Quick Start") { openHelpURL("https://tamok.dev/docs#shortcuts") }
        Button("Support & Troubleshooting") { openHelpURL("https://tamok.dev/support") }
        Divider()
        Button("What’s New in Tamok…") { showsNotes = true }
          .disabled(announcements.pages.isEmpty)
        Button("Send Feedback…") { showsFeedback = true }
      }
    }
    .defaultSize(width: 1080, height: 620)
    .commands { WorkspaceCommands(appearance: appearance) }

    WindowGroup("Terminal", id: DetachedTerminalWindowView.sceneID, for: UUID.self) { $paneID in
      if let paneID {
        DetachedTerminalWindowView(
          workspace: workspace,
          appearance: appearance,
          terminalPreferences: terminalPreferences,
          paneID: paneID
        )
        .environment(\.locale, WorkspaceLocale.english)
      }
    }
    .defaultSize(width: 820, height: 540)

    Window("Open-Source Licenses", id: OpenSourceLicenses.sceneID) {
      OpenSourceLicensesView()
        .environment(\.locale, WorkspaceLocale.english)
    }
    .defaultSize(width: 760, height: 640)
    .commandsRemoved()
    .restorationBehavior(.disabled)

    Settings {
      settingsContent
    }
  }
}

private extension TamokWorkspaceApp {
  var settingsContent: some View {
    let toolbarSettings = ToolbarCustomizationSettings.shared(for: workspace.defaults ?? .standard)
    return TabView {
      VStack(spacing: 0) {
        ScrollView {
          WorkspaceAppearancePicker(appearance: appearance, toolbarSettings: toolbarSettings)
            .padding(20)
        }
        Divider()
        HStack {
          Spacer()
          Button("Reset to Default") {
            appearance.resetDefaults()
            toolbarSettings.resetDefaults()
          }
          .disabled(appearance.isDefault && toolbarSettings.isDefault)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
      }
      .frame(width: 560, height: 620)
      .tabItem { Label("Appearance", systemImage: "sparkles") }

      TerminalSettingsView(appearance: appearance, preferences: terminalPreferences)
        .frame(width: 560, height: 620)
        .tabItem { Label("Terminal", systemImage: "terminal") }

      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          if let local = workspace.local {
            WorkspaceSettingsView(local: local, workspace: workspace)
            Divider()
          }
          FeatureAnnouncementSettings(history: announcements)
          Button("Send Feedback…") { showsSettingsFeedback = true }
            .accessibilityIdentifier("workspace.feedback")
          Divider()
          WorkspaceCrashReportingSettings(
            defaults: workspace.defaults ?? .standard, isFixtures: isFixtures, isDisposable: isDisposable
          )
          OpenSourceLicensesButton()
          Divider()
          if let updates = WorkspaceUpdates.shared {
            UpdateSettings(updates: updates)
          } else {
            Text("This build is not configured for updates.")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
      }
      .frame(width: 560, height: 620)
      .tabItem { Label("General", systemImage: "gearshape") }

      if let notifications = workspace.notifications {
        NotificationSettingsView(settings: notifications.settings, workspace: workspace)
          .frame(width: 560, height: 620)
          .tabItem { Label("Notifications", systemImage: "bell.badge") }
      }

      WorkspaceVoiceSettingsView(settings: workspace.voice.settings)
        .frame(width: 560, height: 620)
        .tabItem { Label("Voice", systemImage: "waveform") }

      WorkspaceIntegrationsSettingsView(njunis: njunis)
        .frame(width: 560, height: 420, alignment: .topLeading)
        .tabItem { Label("Integrations", systemImage: "puzzlepiece.extension") }
    }
    .environment(\.locale, WorkspaceLocale.english)
    .preferredColorScheme(appearance.preferredColorScheme)
    .tint(WorkspaceChrome.selection)
    .sheet(isPresented: $showsSettingsFeedback) {
      WorkspaceFeedbackSheet(diagnostics: WorkspaceFeedbackDiagnostics.collect(workspace: workspace))
        .environment(\.locale, WorkspaceLocale.english)
    }
  }

  /// Desktop notifications and the Dock badge, for the user's own workspace only: fixture and disposable launches
  /// (UI tests, demos) never ask for notification permission.
  func startNotifications() {
    guard workspace.notifications == nil, !isFixtures, !isDisposable else { return }
    let settings = WorkspaceNotificationSettings(defaults: workspace.defaults ?? .standard)
    workspace.startNotifications(WorkspaceNotifications(
      settings: settings, client: LiveUserNotificationClient.makeIfAvailable()
    ))
  }

  func openHelpURL(_ raw: String) {
    if let url = URL(string: raw) {
      NSWorkspace.shared.open(url)
    }
  }
}

/// A normal quit may arrive between exec and publication of the new zmx socket.
final class WorkspaceLifecycle: NSObject, NSApplicationDelegate {
  weak var local: LocalWorkspace?
  weak var workspace: Workspace?

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    workspace?.isTerminating = true
    workspace?.saveLayout()
    guard let local, local.isStartingTerminal else { return .terminateNow }
    Task {
      await local.finishStartingTerminals()
      sender.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }
}

extension FocusedValues {
  @Entry var readerWorkspace: Workspace?
  @Entry var worktreeDraft: Binding<LocalWorktreeDraft?>?
  @Entry var detachedWindowActions: DetachedWindowActions?
}
