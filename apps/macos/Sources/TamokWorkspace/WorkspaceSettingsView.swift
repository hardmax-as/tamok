import SwiftUI

/// General settings for Tamok Workspace: default terminal backend, GitHub lookups, and customizable bottom status bar.
struct WorkspaceSettingsView: View {
  let local: LocalWorkspace
  let workspace: Workspace?
  let statusBarSettings: WorkspaceStatusBarSettings
  let openInCatalog: OpenInCatalog
  @State private var standaloneGitHubLookups: Bool

  init(
    local: LocalWorkspace,
    workspace: Workspace? = nil,
    statusBarSettings: WorkspaceStatusBarSettings? = nil,
    openInCatalog: OpenInCatalog? = nil
  ) {
    self.local = local
    self.workspace = workspace
    self.statusBarSettings = statusBarSettings ?? WorkspaceStatusBarSettings.shared(for: local.defaults)
    self.openInCatalog = openInCatalog ?? workspace?.openIn ?? OpenInCatalog()
    _standaloneGitHubLookups = State(initialValue: local.defaults.bool(forKey: Workspace.localGitHubLookupsKey))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      backendSection
      Divider()
      defaultEditorSection
      Divider()
      githubLookupsSection
      Divider()
      statusBarSection
      Divider()
      memoryBadgesSection
    }
    .task {
      openInCatalog.syncPreferred(from: local.defaults)
      openInCatalog.load()
    }
  }

  private var defaultEditorSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      if openInCatalog.apps.isEmpty {
        HStack {
          Text("Default Editor")
          Spacer()
          Text("Loading…").foregroundStyle(.secondary)
        }
      } else {
        Picker("Default Editor", selection: defaultEditorBinding) {
          ForEach(openInCatalog.apps) { app in
            Text(verbatim: app.name).tag(app.id)
          }
        }
        .accessibilityIdentifier("workspace.settings.defaultEditor")
      }
      Text("Used when clicking Open In in the toolbar or opening files from the diff inspector.")
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var defaultEditorBinding: Binding<String> {
    Binding(
      get: {
        openInCatalog.preferred(using: local.defaults)?.id ?? openInCatalog.apps.first?.id ?? "finder"
      },
      set: { id in
        openInCatalog.setPreferred(id, defaults: local.defaults)
      }
    )
  }

  private var githubLookupsSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Toggle("GitHub Lookups (gh)", isOn: githubLookupsBinding)
        .accessibilityIdentifier("workspace.settings.githubLookups")
      Text("Use your local GitHub CLI (gh) to show pull request badges, open issues, and checks.")
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var githubLookupsBinding: Binding<Bool> {
    Binding(
      get: {
        workspace.map { $0.pullRequestOptIn == .on } ?? standaloneGitHubLookups
      },
      set: { allow in
        standaloneGitHubLookups = allow
        if let workspace {
          Task { await workspace.setLocalGitHubLookups(allow) }
        } else {
          local.defaults.set(allow, forKey: Workspace.localGitHubLookupsKey)
        }
      }
    )
  }

  private var backendSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      if local.backend != nil || local.preferredBackend == .zmx {
        Picker("Default terminal backend", selection: Binding(
          get: { local.preferredBackend },
          set: { local.preferredBackend = $0 }
        )) {
          ForEach(LocalTerminalBackend.allCases) { backend in
            Text(verbatim: backend.title).tag(backend)
          }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("workspace.terminalBackend")
      }

      HStack(spacing: 14) {
        statusLabel(name: "rosta", available: local.rosta != nil)
        if local.backend != nil || local.preferredBackend == .zmx {
          statusLabel(name: "zmx", available: local.backend != nil)
        }
      }
      .font(.caption)

      Text(statusCaption)
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("workspace.terminalBackend.status")
    }
  }

  private var statusBarSection: some View {
    @Bindable var statusBar = statusBarSettings
    return VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("Status Bar").font(.headline)
        Spacer()
        if !statusBar.isStatusBarDefault {
          Button("Reset") { statusBar.resetStatusBarDefaults() }
            .buttonStyle(.borderless)
            .font(.caption)
            .accessibilityIdentifier("workspace.statusBar.reset")
        }
      }

      Toggle("Show Status Bar", isOn: $statusBar.showStatusBar)
        .accessibilityIdentifier("workspace.statusBar.showStatusBar")

      Picker("Style", selection: $statusBar.barStyle) {
        ForEach(WorkspaceStatusBarStyle.allCases) { style in
          Text(verbatim: style.title).tag(style)
        }
      }
      .pickerStyle(.segmented)
      .frame(maxWidth: 260, alignment: .leading)
      .padding(.leading, 16)
      .disabled(!statusBar.showStatusBar)
      .accessibilityIdentifier("workspace.statusBar.style")

      VStack(alignment: .leading, spacing: 6) {
        Toggle("Usage Limits", isOn: $statusBar.showUsageLimits)
          .accessibilityIdentifier("workspace.statusBar.showUsageLimits")
        Toggle("Keep Awake", isOn: $statusBar.showKeepAwake)
          .accessibilityIdentifier("workspace.statusBar.showKeepAwake")
        Toggle("Resources & Cleanup", isOn: $statusBar.showResources)
          .accessibilityIdentifier("workspace.statusBar.showResources")
        Toggle("Listening Ports", isOn: $statusBar.showListeningPorts)
          .accessibilityIdentifier("workspace.statusBar.showListeningPorts")
        Toggle("CLI Tools", isOn: $statusBar.showCLITools)
          .accessibilityIdentifier("workspace.statusBar.showCLITools")
      }
      .padding(.leading, 16)
      .disabled(!statusBar.showStatusBar)

      Text("Right-click the bottom status bar to quickly toggle individual pills.")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
  }

  private var memoryBadgesSection: some View {
    @Bindable var statusBar = statusBarSettings
    return VStack(alignment: .leading, spacing: 6) {
      Text("Memory Usage Badges").font(.headline)
      Toggle("Show memory in sidebar (repositories, worktrees & folders)", isOn: $statusBar.showSidebarMemory)
        .accessibilityIdentifier("workspace.settings.showSidebarMemory")
      Toggle("Show memory in terminal tabs", isOn: $statusBar.showTabMemory)
        .accessibilityIdentifier("workspace.settings.showTabMemory")
      Text("Opt-in live RAM totals from the local host. Uses existing resource samples with no extra polling.")
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func statusLabel(name: String, available: Bool) -> some View {
    Label {
      Text(verbatim: "\(name): \(available ? "Available" : "Unavailable")")
    } icon: {
      Image(systemName: available ? "checkmark.circle.fill" : "circle.dashed")
        .foregroundStyle(available ? Color.green : Color.secondary)
    }
  }

  private var statusCaption: String {
    switch (local.preferredBackend, local.activeStartBackend) {
    case (.rosta, .rosta):
      "New terminals start in rosta. Existing zmx sessions remain readable and attachable."
    case (.rosta, nil):
      "rosta is unavailable. Reinstall Tamok Workspace or tamok-keeper to start local terminals."
    case (.zmx, .zmx):
      "New terminals start in zmx (explicit opt-in). Existing rosta tabs keep working."
    case (.zmx, nil):
      "zmx is unavailable. Install zmx or switch back to rosta in Settings."
    case (.rosta, .zmx), (.zmx, .rosta):
      "New terminals start in rosta."
    }
  }
}
