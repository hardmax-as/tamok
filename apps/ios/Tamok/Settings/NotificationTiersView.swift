import SwiftUI
import TamokClient
import TamokProtocol

/// Opt-in Keep Awake section inside `HostSettingsScreen` (`TAM-243`).
struct KeepAwakeSettingsSection: View {
  let host: HostLink
  @State private var isSaving = false
  @State private var error: String?

  private var mode: KeepAwakeMode? {
    host.store.hostSettings?.keepAwakeMode
  }

  var body: some View {
    if let mode {
      Section {
        Picker(selection: Binding(get: { mode }, set: { next in Task { await save(next) } })) {
          ForEach(KeepAwakeMode.allCases, id: \.self) { choice in
            Text(verbatim: choice.title).tag(choice)
          }
        } label: {
          HStack(spacing: 6) {
            Text("Keep Mac awake")
              .font(.hanken(.body))
              .foregroundStyle(Palette.ink)
            if isSaving {
              ProgressView().controlSize(.mini)
            }
          }
        }
        .disabled(isSaving || !host.store.connection.isLive)
        .accessibilityIdentifier("setting-keep-awake-mode")

        if host.store.hostStatus?.keepAwakeActive == true {
          LabeledContent("Status") {
            Label("Active", systemImage: "cup.and.saucer.fill")
              .font(.hanken(.footnote, weight: .semibold))
              .foregroundStyle(Palette.edgeWorking)
          }
          .accessibilityIdentifier("setting-keep-awake-active")
        }

        if let error {
          Text(verbatim: error)
            .font(.hanken(.footnote))
            .foregroundStyle(Palette.failed)
        }
      } header: {
        Text("Keep Awake")
      } footer: {
        Text(
          "Prevents idle system sleep while agents run. Your display can still lock and sleep while the Mac, "
            + "Tailscale, and coding agents stay awake."
        )
      }
      .listRowBackground(Palette.card)
    }
  }

  private func save(_ next: KeepAwakeMode) async {
    guard next != mode, !isSaving else { return }
    isSaving = true
    defer { isSaving = false }
    do {
      try await host.client.updateSettings([NotificationRulesEditor.keepAwakeChange(next)])
      error = nil
    } catch {
      self.error = HostSettingsModel.message(error, doing: "save Keep Awake")
    }
  }
}

/// Granular notification tier, per-event priority, Done threshold, and mute management (`TAM-255`).
struct NotificationTiersView: View {
  let host: HostLink
  @AppStorage(InboxStorageKey.pinned) private var storedPinned = ""
  @State var isSaving = false
  @State private var error: String?

  var preferences: NotificationPreferences {
    host.store.hostSettings?.notificationPreferences ?? .default
  }

  var body: some View {
    Form {
      tierSection
      prioritySection
      durationSection
      oneShotDoneSection
      sessionRulesSection
      worktreeRulesSection
      repoRulesSection
      if let error {
        Section {
          Text(verbatim: error)
            .font(.hanken(.footnote))
            .foregroundStyle(Palette.failed)
        }
        .listRowBackground(Palette.card)
      }
    }
    .settingsStyle()
    .navigationTitle("Notification Rules")
    .navigationBarTitleDisplayMode(.inline)
    .task(id: "\(storedPinned)|\(preferences.tier.rawValue)|\(host.store.connection.isLive)") {
      await syncPinnedIfNeeded()
    }
    .accessibilityIdentifier("notification-tiers-view")
  }

  private var tierSection: some View {
    Section {
      Picker("Alert tier", selection: Binding(
        get: { preferences.tier },
        set: { tier in
          var updated = preferences
          updated.tier = tier
          Task { await save(updated) }
        }
      )) {
        ForEach(NotificationTier.allCases, id: \.self) { tier in
          Text(verbatim: tier.title).tag(tier)
        }
      }
      .disabled(isSaving || !host.store.connection.isLive)
      .accessibilityIdentifier("setting-notification-tier")
    } header: {
      Text("Tier")
    } footer: {
      Text(verbatim: preferences.tier.detail)
    }
    .listRowBackground(Palette.card)
  }

  private var prioritySection: some View {
    Section {
      Picker("Approvals & questions", selection: Binding(
        get: { preferences.approvalPriority },
        set: { priority in
          var updated = preferences
          updated.approvalPriority = priority
          Task { await save(updated) }
        }
      )) {
        ForEach(NotificationDeliveryPriority.approvalChoices, id: \.self) { priority in
          Text(verbatim: priority.title).tag(priority)
        }
      }
      .disabled(isSaving || !host.store.connection.isLive)
      .accessibilityIdentifier("setting-approval-priority")

      Picker("Done", selection: Binding(
        get: { preferences.donePriority },
        set: { priority in
          var updated = preferences
          updated.donePriority = priority
          Task { await save(updated) }
        }
      )) {
        ForEach(NotificationDeliveryPriority.doneChoices, id: \.self) { priority in
          Text(verbatim: priority.title).tag(priority)
        }
      }
      .disabled(isSaving || !host.store.connection.isLive)
      .accessibilityIdentifier("setting-done-priority")
    } header: {
      Text("Priority")
    } footer: {
      Text("Passive notifications arrive quietly without sound. Silent suppresses that category.")
    }
    .listRowBackground(Palette.card)
  }

  private var durationSection: some View {
    Section {
      Picker("Minimum Done duration", selection: Binding(
        get: { NotificationRulesEditor.pickerDuration(for: preferences) },
        set: { seconds in
          var updated = preferences
          updated.minimumDoneSeconds = seconds > 0 ? seconds : nil
          Task { await save(updated) }
        }
      )) {
        ForEach(NotificationPreferences.minimumDoneDurationChoices, id: \.self) { choice in
          Text(verbatim: NotificationRulesEditor.minimumDoneLabel(choice)).tag(choice)
        }
      }
      .disabled(isSaving || !host.store.connection.isLive)
      .accessibilityIdentifier("setting-minimum-done-duration")
    } header: {
      Text("Done Threshold")
    } footer: {
      Text("Suppress Done alerts when an agent finished faster than this duration.")
    }
    .listRowBackground(Palette.card)
  }

  private func syncPinnedIfNeeded() async {
    guard host.store.connection.isLive, !isSaving,
          let change = NotificationRulesEditor.pinnedSyncChangeIfNeeded(
            storedPinned: storedPinned,
            hostId: host.id,
            current: host.store.hostSettings?.notificationPreferences
          )
    else { return }
    try? await host.client.updateSettings([change])
  }

  func save(_ next: NotificationPreferences) async {
    let synced = NotificationRulesEditor.syncingPinnedSessions(from: storedPinned, hostId: host.id, in: next)
    guard let change = NotificationRulesEditor.preferencesChange(synced), !isSaving else { return }
    isSaving = true
    defer { isSaving = false }
    do {
      try await host.client.updateSettings([change])
      error = nil
    } catch {
      self.error = HostSettingsModel.message(error, doing: "save notification rules")
    }
  }
}
