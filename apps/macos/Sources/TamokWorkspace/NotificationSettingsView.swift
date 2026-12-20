import AppKit
import SwiftUI
import TamokClient
import TamokProtocol

/// Settings → Notifications: what Workspace tells you on this Mac, with which sound, the Dock badge,
/// synced iPhone push defaults, and per-repo / per-worktree / per-tab overrides.
struct NotificationSettingsView: View {
  @Bindable var settings: WorkspaceNotificationSettings
  var workspace: Workspace?
  /// False outside an app bundle (`swift run`), where macOS cannot deliver notifications.
  var deliveryAvailable = LiveUserNotificationClient.isAvailable

  private var primaryLocalHost: WorkspaceHost? {
    workspace?.localHosts.first
  }

  private var hostSettings: HostSettings? {
    primaryLocalHost?.store.hostSettings
  }

  private var hostPreferences: NotificationPreferences {
    hostSettings?.notificationPreferences ?? .default
  }

  var body: some View {
    Form {
      Section {
        Toggle("Desktop Notifications", isOn: $settings.enabled)
          .accessibilityIdentifier("workspace.notifications.enabled")
        Toggle("Only When Tamok Is in the Background", isOn: $settings.onlyWhenInactive)
          .disabled(!settings.enabled)
          .accessibilityIdentifier("workspace.notifications.onlyWhenInactive")
        if !deliveryAvailable {
          Text("This build is not running as an app, so macOS will not show its notifications.")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      } footer: {
        Text("Workspace only tells you and opens the tab when you click. It never answers or types for you.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      Section("Events") {
        eventRow(.needsYou, isOn: $settings.notifyNeedsYou, detail: "A permission, a question or input")
        eventRow(.failed, isOn: $settings.notifyFailed, detail: "An agent stopped with an error")
        eventRow(.done, isOn: $settings.notifyDone, detail: "After at least 10 seconds of work")
      }

      Section {
        Toggle("Dock Badge", isOn: $settings.dockBadge)
          .accessibilityIdentifier("workspace.notifications.dockBadge")
        Toggle("Hoist Worktrees That Need You", isOn: $settings.hoistNeedsYou)
          .accessibilityIdentifier("workspace.notifications.hoist")
      } footer: {
        Text(
          "The badge counts sessions that need you and unread tabs. "
            + "Right-click any repository, worktree, or tab to customize its alerts."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }

      if let hostSettings {
        iPhonePushSection(hostSettings: hostSettings)
      }

      customRulesSection

      HStack {
        Spacer()
        Button("Reset to Default") { settings.resetDefaults() }
      }
    }
    .formStyle(.grouped)
  }

  private func iPhonePushSection(hostSettings: HostSettings) -> some View {
    Section {
      Toggle("Push When Agents Finish (Global)", isOn: Binding(
        get: { hostSettings.pushDone },
        set: { next in
          workspace?.updateLocalHostNotificationSettings([
            SettingChange(key: HostSettingKey.pushDone, value: .bool(next)),
          ])
        }
      ))
      .disabled(!hostSettings.pushEnabled)
      .accessibilityIdentifier("workspace.notifications.iphone.pushDone")

      Picker("iPhone Alert Tier", selection: Binding(
        get: { hostPreferences.tier },
        set: { tier in
          var updated = hostPreferences
          updated.tier = tier
          saveHostPreferences(updated)
        }
      )) {
        ForEach(NotificationTier.allCases, id: \.self) { tier in
          Text(verbatim: tier.title).tag(tier)
        }
      }
      .disabled(!hostSettings.pushEnabled)
      .accessibilityIdentifier("workspace.notifications.iphone.tier")

      Picker("Minimum Done Duration", selection: Binding(
        get: { NotificationRulesEditor.pickerDuration(for: hostPreferences) },
        set: { seconds in
          var updated = hostPreferences
          updated.minimumDoneSeconds = seconds > 0 ? seconds : nil
          saveHostPreferences(updated)
        }
      )) {
        ForEach(NotificationPreferences.minimumDoneDurationChoices, id: \.self) { choice in
          Text(verbatim: NotificationRulesEditor.minimumDoneLabel(choice)).tag(choice)
        }
      }
      .disabled(!hostSettings.pushEnabled)
      .accessibilityIdentifier("workspace.notifications.iphone.minDone")
    } header: {
      Text("iPhone Push Defaults")
    } footer: {
      Text(
        "Synced with your local Tamok host. Even when global Done alerts are off, "
          + "per-repository, per-worktree, and per-tab rules still notify both Mac and iPhone."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }

  private func saveHostPreferences(_ updated: NotificationPreferences) {
    guard let change = NotificationRulesEditor.preferencesChange(updated) else { return }
    workspace?.notifications?.recordSyncedHostPreferences(updated)
    workspace?.updateLocalHostNotificationSettings([change])
  }

  private func eventRow(_ event: WorkspaceNotificationEvent, isOn: Binding<Bool>, detail: String) -> some View {
    HStack(spacing: 12) {
      Toggle(isOn: isOn) {
        VStack(alignment: .leading, spacing: 2) {
          Text(event.label)
          Text(detail).font(.caption).foregroundStyle(.secondary)
        }
      }
      .accessibilityIdentifier("workspace.notifications.\(event.rawValue)")
      Spacer()
      Picker("Sound", selection: soundBinding(event)) {
        ForEach(WorkspaceNotificationSound.allCases) { sound in
          Text(sound.label).tag(sound)
        }
      }
      .labelsHidden()
      .frame(width: 130)
      .accessibilityLabel("\(event.label) sound")
      .accessibilityIdentifier("workspace.notifications.sound.\(event.rawValue)")
    }
    .disabled(!settings.enabled)
  }

  /// Choosing a sound plays it once, so the user hears what they picked.
  private func soundBinding(_ event: WorkspaceNotificationEvent) -> Binding<WorkspaceNotificationSound> {
    Binding(
      get: { settings.sound(for: event) },
      set: { sound in
        settings.setSound(sound, for: event)
        switch sound {
        case .off: break
        case .system: NSSound.beep()
        default: sound.systemSoundName.flatMap { NSSound(named: NSSound.Name($0)) }?.play()
        }
      }
    )
  }
}

private extension NotificationSettingsView {
  var customRulesSection: some View {
    let sortedRepos = settings.repoRules.keys.sorted()
    let sortedWorktrees = settings.worktreeRules.keys.sorted()
    let sortedSessions = settings.sessionRules.keys.sorted()
    let armedOneShot = settings.notifyOnceDone
    return Section {
      if !settings.hasScopedRules {
        Text(
          "No custom rules yet. Right-click any repository, worktree, or tab "
            + "to set All Alerts (incl. Done), Needs You Only, Mute, or Ping Once When Done."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      } else {
        ForEach(armedOneShot, id: \.self) { rawKey in
          scopedRuleRow(
            icon: "bell.badge.fill",
            iconColor: .green,
            title: tabLabel(for: rawKey),
            subtitle: "Ping once when done · auto-clears",
            onRemove: {
              if let key = HostSessionKey(rawKey) {
                workspace?.notifications?.toggleNotifyOnceDone(key)
              }
            }
          )
        }
        ForEach(sortedRepos, id: \.self) { path in
          if let mode = settings.repoRules[path] {
            scopedRuleRow(
              icon: "folder",
              iconColor: mode == .all ? .green : .secondary,
              title: NotificationRulesEditor.repoDisplayName(path),
              subtitle: "Repository · \(mode.title)",
              onRemove: { workspace?.notifications?.setRepoRule(nil, for: path) }
            )
          }
        }
        ForEach(sortedWorktrees, id: \.self) { path in
          if let mode = settings.worktreeRules[path] {
            scopedRuleRow(
              icon: "arrow.triangle.branch",
              iconColor: mode == .all ? .green : .secondary,
              title: NotificationRulesEditor.repoDisplayName(path),
              subtitle: "Worktree · \(mode.title)",
              onRemove: { workspace?.notifications?.setWorktreeRule(nil, for: path) }
            )
          }
        }
        ForEach(sortedSessions, id: \.self) { rawKey in
          if let mode = settings.sessionRules[rawKey] {
            scopedRuleRow(
              icon: "terminal",
              iconColor: mode == .all ? .green : .secondary,
              title: tabLabel(for: rawKey),
              subtitle: "Tab · \(mode.title)",
              onRemove: {
                if let key = HostSessionKey(rawKey) {
                  workspace?.notifications?.setSessionRule(nil, for: key)
                }
              }
            )
          }
        }
        HStack {
          Spacer()
          Button("Clear All Custom Rules") {
            workspace?.notifications?.clearAllScopedRules()
          }
        }
      }
    } header: {
      Text("Custom Rules (Repo → Worktree → Tab)")
    }
  }

  func scopedRuleRow(
    icon: String,
    iconColor: Color,
    title: String,
    subtitle: String,
    onRemove: @escaping () -> Void
  ) -> some View {
    HStack(spacing: 10) {
      Image(systemName: icon)
        .font(.caption)
        .foregroundStyle(iconColor)
        .frame(width: 16)
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: title).lineLimit(1)
        Text(verbatim: subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
      Spacer()
      Button("Inherit", action: onRemove)
        .buttonStyle(.borderless)
        .font(.caption)
    }
  }

  func tabLabel(for rawKey: String) -> String {
    guard let key = HostSessionKey(rawKey), let workspace else { return rawKey }
    let wording = workspace.attentionWording(for: key)
    return wording.title.isEmpty ? wording.agent : "\(wording.agent) · \(wording.title)"
  }
}
