import Foundation
import Observation
import TamokClient
import TamokProtocol

/// The host's settings on the phone (TAM-50), shared by the onboarding and Settings. Reads freely; every
/// write runs only from a tap. Hook changes take two taps: the dry run (`plan`), then `applyPlan`.
@Observable
final class HostSettingsModel {
  let store: HostStore
  private let client: (any HostClient)?
  /// The last failure, shown under the section that caused it.
  private(set) var error: String?
  /// Keys being saved now (their toggles show progress and stay disabled).
  private(set) var saving: Set<String> = []
  private(set) var isLoading = false
  private(set) var isPlanning = false
  private(set) var isApplying = false
  private(set) var isRestarting = false
  private(set) var isLoadingNjunis = false
  private(set) var isInstallingNjunis = false
  /// Set after a restart was asked for, until the host is back.
  private(set) var restartRequested = false
  /// The dry run on screen, waiting for the second tap.
  var shownPlan: HookPlan?

  init(store: HostStore, client: (any HostClient)?) {
    self.store = store
    self.client = client
  }

  var settings: HostSettings? {
    store.hostSettings
  }

  var njunisProgress: NjunisInstallProgress? {
    store.njunisInstallProgress
  }

  var canInstallNjunis: Bool {
    canUse && settings?.njunisInstallSupported == true
  }

  var canUse: Bool {
    client != nil && store.connection.isLive
  }

  func load() async {
    guard let client, !isLoading else { return }
    isLoading = true
    defer { isLoading = false }
    do {
      try await client.readSettings()
      error = nil
    } catch {
      self.error = Self.message(error, doing: "read the Mac's settings")
    }
  }

  func set(_ key: String, _ value: Bool) async {
    await save([SettingChange(key: key, value: .bool(value))], key: key)
  }

  func setHostName(_ name: String) async {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed != settings?.hostName else { return }
    await save([SettingChange(key: HostSettingKey.hostName, value: .string(trimmed))], key: HostSettingKey.hostName)
  }

  /// Days before the Mac deletes uploaded attachments (TAM-25); 0 keeps them.
  func setRetention(days: Int) async {
    guard HostSettingKey.attachmentRetentionChoices.contains(days), days != settings?.attachmentRetentionDays else {
      return
    }
    let key = HostSettingKey.attachmentRetentionDays
    await save([SettingChange(key: key, value: .string(String(days)))], key: key)
  }

  private func save(_ changes: [SettingChange], key: String) async {
    guard let client else { return }
    saving.insert(key)
    defer { saving.remove(key) }
    do {
      try await client.updateSettings(changes)
      error = nil
    } catch {
      self.error = Self.message(error, doing: "save that")
    }
  }

  /// First tap: the host's dry run, shown as a sheet.
  func plan(_ action: HookPlan.Action) async {
    guard let client else { return }
    isPlanning = true
    defer { isPlanning = false }
    do {
      try await client.planHooks(action)
      shownPlan = store.hookPlan
      error = nil
    } catch {
      self.error = Self.message(error, doing: "check the hooks files")
    }
  }

  /// Second tap: applies exactly the plan that was shown.
  func applyPlan() async {
    guard let client, let plan = shownPlan else { return }
    isApplying = true
    defer { isApplying = false }
    do {
      try await client.applyHooks(planId: plan.id)
      shownPlan = nil
      error = nil
    } catch {
      shownPlan = nil
      self.error = Self.message(error, doing: "change the hooks")
    }
  }

  /// Restarts tamok-host's own service; the app reconnects by itself.
  func restartHost() async {
    guard let client else { return }
    isRestarting = true
    defer { isRestarting = false }
    do {
      try await client.restartHost()
      restartRequested = true
      error = nil
    } catch {
      self.error = Self.message(error, doing: "restart tamok-host")
    }
  }

  func revoke(_ deviceId: String) async {
    guard let client else { return }
    do {
      try await client.revokeDevice(deviceId)
      error = nil
    } catch {
      self.error = Self.message(error, doing: "unpair that device")
    }
  }

  /// Read-only check of Njunis app, daemon `/healthz` capture hooks, and install state (TAM-152).
  func loadNjunisStatus() async {
    guard let client, canInstallNjunis, !isLoadingNjunis else { return }
    isLoadingNjunis = true
    defer { isLoadingNjunis = false }
    do {
      try await client.readNjunisInstallStatus()
      error = nil
    } catch {
      self.error = Self.message(error, doing: "check Njunis on your Mac")
    }
  }

  /// Explicit tap: asks the Mac host to verify, install (if absent), open `njunis://setup-capture`, and connect.
  func installNjunis() async {
    guard let client, canInstallNjunis, !isInstallingNjunis else { return }
    isInstallingNjunis = true
    defer { isInstallingNjunis = false }
    do {
      try await client.installNjunis()
      error = nil
    } catch {
      self.error = Self.message(error, doing: "install Njunis on your Mac")
    }
  }

  func dismissError() {
    error = nil
  }

  /// Names for the keys a restart is waiting on ("Njunis", "Notifications").
  static func title(for key: String) -> String {
    titles[key] ?? key
  }

  private static let titles = [
    HostSettingKey.pushEnabled: "Notifications",
    HostSettingKey.pushDone: "Done notifications",
    HostSettingKey.pushPreview: "Preview text",
    HostSettingKey.pushCI: "CI notifications",
    HostSettingKey.githubLookups: "Pull requests from GitHub",
    HostSettingKey.pushLimits: "Usage-limit notifications",
    HostSettingKey.pushRelay: "Push relay",
    HostSettingKey.njunisEnabled: "Njunis earnings",
    HostSettingKey.hostName: "Host name",
    HostSettingKey.attachmentRetentionDays: "Attachment cleanup",
    HostSettingKey.agentSessionSearch: "Session search",
  ]

  static func message(_ error: ConnectionError, doing action: String) -> String {
    switch error {
    case let .server(wire): wire.message
    case .notConnected: "Not connected to the Mac, so Tamok could not \(action)."
    case .timeout: "The Mac did not answer in time, so Tamok could not \(action)."
    default: "Tamok could not \(action): \(error.message)"
    }
  }
}
