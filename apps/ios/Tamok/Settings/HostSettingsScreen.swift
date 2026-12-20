import SwiftUI
import TamokClient
import TamokProtocol

/// One machine's own settings (TAM-50, per machine since TAM-55): its name on this phone and on the machine,
/// address, connection, latency and power, notifications it sends, your tools and hooks on it, its paired devices,
/// and Remove. Reads freely; every write runs only from a tap.
struct HostSettingsScreen: View {
  let host: HostLink
  @Environment(\.dismiss) private var dismiss
  @AppStorage(InboxStorageKey.pinned) private var storedPinned = ""
  @State private var settings: HostSettingsModel
  @State private var removing: HostLink?

  init(host: HostLink) {
    self.host = host
    _settings = State(initialValue: HostSettingsModel(store: host.store, client: host.client))
  }

  private var pinnedSyncKey: String {
    let tier = host.store.hostSettings?.notificationPreferences?.tier.rawValue ?? ""
    return "\(storedPinned)|\(tier)|\(host.store.connection.isLive)"
  }

  var body: some View {
    Form {
      MachineSection(host: host, settings: settings, removing: $removing)
      LocalModelsLink(host: host)
        .listRowBackground(Palette.card)

      if !host.isDemo {
        MachineActivitySection(host: host)
      }

      if settings.settings != nil {
        Section {
          HostNotificationToggles(model: settings)
          if let prefs = settings.settings?.notificationPreferences {
            NavigationLink {
              NotificationTiersView(host: host)
            } label: {
              LabeledContent("Notification Rules") {
                Text(verbatim: NotificationRulesEditor.summary(for: prefs))
                  .font(.hanken(.footnote))
                  .foregroundStyle(Palette.inkSecondary)
              }
            }
            .accessibilityIdentifier("setting-notification-rules")
          }
        } header: {
          Text("Notifications from \(settings.settings?.hostName ?? host.name)")
        }
        .listRowBackground(Palette.card)

        KeepAwakeSettingsSection(host: host)

        Section {
          NavigationLink {
            AutomationsView(host: host)
          } label: {
            LabeledContent("Automations") {
              Text("Local-first")
                .font(.hanken(.footnote))
                .foregroundStyle(Palette.inkSecondary)
            }
          }
          .accessibilityIdentifier("setting-automations")
        } header: {
          Text("Automations")
        } footer: {
          Text(
            "Start fresh isolated worktree branches on a schedule or GitHub event. "
              + "Pauses automatically at 80% weekly usage."
          )
        }
        .listRowBackground(Palette.card)

        Section {
          NavigationLink {
            WorktreeCleanupView(host: host)
          } label: {
            LabeledContent("Worktree Cleanup") {
              Text("On-demand")
                .font(.hanken(.footnote))
                .foregroundStyle(Palette.inkSecondary)
            }
          }
          .accessibilityIdentifier("setting-worktree-cleanup")
        } header: {
          Text("Storage")
        } footer: {
          Text("Inspect Git worktree disk usage on this Mac and remove finished branches after confirmation.")
        }
        .listRowBackground(Palette.card)

        if settings.settings?.githubLookups != nil {
          Section {
            HostSettingToggle(
              model: settings, key: HostSettingKey.githubLookups, title: "Pull requests from GitHub",
              subtitle: "Badges and details through gh. GitHub sees each session's repository and branch name."
            )
          } header: {
            Text("GitHub")
          }
          .listRowBackground(Palette.card)
        }

        if settings.settings?.agentSessionSearch != nil {
          Section {
            NavigationLink("Session search") { SessionSearchSettings(host: host.sessionSearchHost) }
          }
          .listRowBackground(Palette.card)
        }
        AttachmentSettingsSection(model: settings)
        if let machine = settings.settings?.machine, !machine.isEmpty {
          MachineToolsSection(tools: machine, settings: settings)
        }
        ToolsSection(settings: settings)
        IntegrationsSection(settings: settings)
        DevicesSection(settings: settings)
      }
    }
    .settingsStyle()
    .navigationTitle(host.name)
    .navigationBarTitleDisplayMode(.inline)
    .task(id: host.store.connection.isLive) {
      if host.store.connection.isLive {
        await settings.load()
        await settings.loadNjunisStatus()
      }
    }
    .task(id: pinnedSyncKey) {
      guard host.store.connection.isLive,
            let change = NotificationRulesEditor.pinnedSyncChangeIfNeeded(
              storedPinned: storedPinned,
              hostId: host.id,
              current: host.store.hostSettings?.notificationPreferences
            )
      else { return }
      try? await host.client.updateSettings([change])
    }
    .sheet(item: $settings.shownPlan) { plan in
      HookPlanSheet(model: settings, plan: plan)
    }
    .removeMachineDialog(removing: $removing) { dismiss() }
    .accessibilityIdentifier("host-settings-\(host.id)")
  }
}

/// The machine: names, address, connection, power, what waits for a restart, Remove.
private struct MachineSection: View {
  @Environment(AppModel.self) private var model
  let host: HostLink
  let settings: HostSettingsModel
  @Binding var removing: HostLink?
  @State private var name = ""
  @State private var phoneName = ""

  var body: some View {
    Section {
      if let record = host.record {
        LabeledContent("Name on this phone") {
          TextField(record.hostName, text: $phoneName)
            .multilineTextAlignment(.trailing)
            .submitLabel(.done)
            .onSubmit { model.rename(hostId: host.id, to: phoneName) }
            .onAppear { phoneName = record.displayName ?? "" }
            .accessibilityIdentifier("settings-host-display-name")
        }
      }
      if let saved = settings.settings?.hostName {
        LabeledContent("Machine name") {
          TextField("Host name", text: $name)
            .multilineTextAlignment(.trailing)
            .submitLabel(.done)
            .onSubmit { Task { await settings.setHostName(name) } }
            .onAppear { name = saved }
            .onChange(of: saved) { _, new in name = new }
            .accessibilityIdentifier("settings-host-name")
        }
      }
      if let record = host.record {
        LabeledContent("Address") {
          Text(verbatim: record.endpoint.displayName)
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .accessibilityIdentifier("settings-host-address")
      }
      LabeledContent("Connection") {
        Text(ConnectionBanner.title(for: host.store.connection, isDemo: host.isDemo))
      }
      .accessibilityIdentifier("settings-host-connection")
      if let latency = host.store.latency, host.store.connection.isLive {
        LabeledContent("Round trip") {
          Text(verbatim: ConnectionPill.latencyText(latency))
            .monospacedDigit()
        }
      }
      RestartNotice(model: settings)
      if !host.isDemo {
        Button("Remove this machine", role: .destructive) {
          removing = host
        }
        .accessibilityIdentifier("settings-unpair")
      }
    } header: {
      Text("Machine")
    } footer: {
      if !host.isDemo {
        Text("The name on this phone is only for you. The name on the machine shows in its notifications.")
      }
    }
    .listRowBackground(Palette.card)
  }
}

/// What the Mac has for Tamok: Tailscale, the GitHub CLI and OpenCode. Read-only.
private struct MachineToolsSection: View {
  let tools: [DetectedTool]
  let settings: HostSettingsModel

  var body: some View {
    Section {
      ForEach(tools) { tool in
        ToolRow(tool: tool, model: settings)
      }
    } header: {
      Text("This Mac")
    }
    .listRowBackground(Palette.card)
  }
}

/// Hooks and terminals, with Install and Remove hooks.
private struct ToolsSection: View {
  let settings: HostSettingsModel

  var body: some View {
    Section {
      ForEach((settings.settings?.tools ?? []).filter { $0.kind != .integration }) { tool in
        ToolRow(tool: tool, model: settings)
      }
      if settings.settings?.tools.contains(where: { $0.kind == .agentHooks && $0.state == .connected }) == true {
        Button("Remove Tamok's hooks", role: .destructive) {
          Task { await settings.plan(.uninstall) }
        }
        .disabled(settings.isPlanning)
        .accessibilityIdentifier("settings-remove-hooks")
      }
      ErrorLine(model: settings)
    } header: {
      Text("Your tools")
    } footer: {
      Text("Hook changes show every file first and need a second tap. Backups are kept next to each file.")
    }
    .listRowBackground(Palette.card)
  }
}

/// Optional integrations (Njunis), always reachable even when skipped during onboarding (TAM-152).
private struct IntegrationsSection: View {
  let settings: HostSettingsModel

  var body: some View {
    Section {
      NjunisIntegrationCard(model: settings, showToggle: true)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
    } header: {
      Text("Integrations")
    } footer: {
      Text("Tamok never assumes Njunis is installed. Enable or install it anytime.")
    }
    .task(id: settings.njunisProgress?.phase) {
      guard settings.njunisProgress?.phase == .awaitingSetup else { return }
      while !Task.isCancelled, settings.njunisProgress?.phase == .awaitingSetup {
        try? await Task.sleep(for: .seconds(2))
        await settings.loadNjunisStatus()
      }
    }
  }
}

/// Every device paired with the machine; any but this one can be unpaired.
private struct DevicesSection: View {
  let settings: HostSettingsModel
  @State private var revoking: PairedDeviceInfo?

  var body: some View {
    Section {
      ForEach(settings.settings?.devices ?? []) { device in
        HStack {
          VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: device.name + (device.isThisDevice ? " (this iPhone)" : ""))
              .foregroundStyle(Palette.ink)
            Text(verbatim: "Paired " + device.pairedAt.formatted(date: .abbreviated, time: .omitted)
              + (device.hasPush ? " · notifications" : ""))
              .font(.hanken(.footnote))
              .foregroundStyle(Palette.inkSecondary)
          }
          Spacer()
          if !device.isThisDevice {
            Button("Revoke", role: .destructive) { revoking = device }
              .buttonStyle(.borderless)
              .accessibilityIdentifier("device-revoke-\(device.id)")
          }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("device-\(device.id)")
      }
    } header: {
      Text("Paired devices")
    } footer: {
      Text("A revoked device's token stops working at once. It can pair again with a new code.")
    }
    .listRowBackground(Palette.card)
    .confirmationDialog(
      "Revoke \(revoking?.name ?? "this device")?",
      isPresented: Binding(get: { revoking != nil }, set: {
        if !$0 {
          revoking = nil
        }
      }),
      titleVisibility: .visible
    ) {
      Button("Revoke", role: .destructive) {
        if let device = revoking {
          Task { await settings.revoke(device.id) }
        }
        revoking = nil
      }
      .accessibilityIdentifier("device-revoke-confirm")
    }
  }
}
