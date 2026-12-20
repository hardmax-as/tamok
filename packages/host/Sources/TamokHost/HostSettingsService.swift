import Foundation
import TamokProtocol

/// The phone's view of the host's settings (TAM-50): reads config.json and what is installed, writes only
/// the allow-listed keys (`HostSettingsFile`), applies what it can at once and says what needs a restart,
/// plans and applies hook installs, unpairs devices, and restarts the host's own service on request.
///
/// It never restarts, stops or types into an agent. Hooks go only into the configured home directory (a
/// throwaway one in fixture mode and in tests). Auditing is the connection's job (`ClientConnection`).
public actor HostSettingsService {
  /// What the service may look at and touch. Tests and fixture mode pass a throwaway home.
  public struct Environment: Sendable {
    /// The home directory whose `.claude/settings.json` and `.codex/hooks.json` hold the hooks.
    public var home: URL
    /// The installed host executable both agents call to forward a hook.
    public var executablePath: String
    /// Terminal sources: their state, given the ids that are registered now.
    public var terminals: @Sendable (_ active: [String]) async -> [DetectedTool]
    /// Whether the Njunis daemon answers on its port (no token is read for this).
    public var njunisReachable: @Sendable () async -> Bool
    /// Restarts the host's own service; nil when the host cannot (not under launchd).
    public var restart: (@Sendable () async -> Void)?
    /// The GitHub CLI is installed, so PR lookups are possible and the phone should ask about them once.
    public var githubCLI: Bool
    /// The switch both GitHub readers check; nil when this host has no GitHub readers (the setting is hidden).
    public var githubLookups: GitHubLookups?
    /// Whether Hardmax's APNs keys are in this Mac's Keychain (TAM-147), checked without reading them and without
    /// a prompt; nil when unknown.
    public var apnsKeysPresent: @Sendable () -> Bool? = { nil }
    /// The Mac's own tools for onboarding (`MachineTools`), given the GitHub setting; nil sends none, as older
    /// hosts did.
    public var machine: (@Sendable (_ githubLookups: Bool?) async -> [DetectedTool])?
    /// Verified one-tap Njunis installer (TAM-152); nil when not configured on this host.
    public var njunisInstaller: NjunisInstaller?

    public init(
      home: URL,
      executablePath: String,
      terminals: @escaping @Sendable ([String]) async -> [DetectedTool] = { _ in [] },
      njunisReachable: @escaping @Sendable () async -> Bool = { false },
      restart: (@Sendable () async -> Void)? = nil,
      githubCLI: Bool = false,
      githubLookups: GitHubLookups? = nil
    ) {
      self.githubCLI = githubCLI
      self.githubLookups = githubLookups
      self.home = home
      self.executablePath = executablePath
      self.terminals = terminals
      self.njunisReachable = njunisReachable
      self.restart = restart
    }
  }

  /// What the running host does now. Live keys follow writes; the others keep the start-up value.
  public struct Live: Equatable, Sendable {
    public var hostName: String
    public var pushEnabled: Bool
    public var pushDone: Bool
    public var pushPreview: Bool
    public var pushLimits: Bool
    public var pushCI: Bool = true
    public var agentSessionSearch = false
    /// PR lookups through GitHub (`GitHubLookups`); off unless config.json says true.
    public var githubLookups: Bool = false
    /// Relay mode (TAM-147). Takes effect after a restart.
    public var pushRelay = false
    public var njunisEnabled: Bool
    /// Applied at once to the attachment store (TAM-25).
    public var attachmentRetentionDays: Int = HostSettingKey.defaultAttachmentRetentionDays
    /// Opt-in Keep Awake mode (TAM-243), applied live.
    public var keepAwakeMode: KeepAwakeMode = .off
    /// Granular notification tiers, priorities, and mute lists (TAM-255), applied live.
    public var notificationPreferences: NotificationPreferences = .default
  }

  static let planLifetime: TimeInterval = 300

  let directory: URL
  private let supportsSearch: Bool
  private var defaultHostName: String
  let environment: Environment
  let registry: SessionRegistry
  let devices: DeviceStore
  /// Set once an admitted restart is on its way; the host exits when it runs.
  var restartScheduled = false
  private let hostStatus: HostStatusSource
  private let keepAwake: KeepAwakeController?
  private let push: PushNotifier?
  private let limitPush: UsageLimitNotifier?
  private let attachments: AttachmentStore?
  /// Deletes a revoked device's relay registration (TAM-147); nil when this run does not use the relay.
  let relay: PushRelaySender?
  let now: @Sendable () -> Date
  public private(set) var live: Live
  var plans: [String: StoredPlan] = [:]

  struct StoredPlan {
    var plan: HookPlan
    var fingerprints: [String: String]
  }

  public init(
    config: HostConfig,
    environment: Environment,
    registry: SessionRegistry,
    devices: DeviceStore,
    hostStatus: HostStatusSource,
    keepAwake: KeepAwakeController? = nil,
    push: PushNotifier? = nil,
    limitPush: UsageLimitNotifier? = nil,
    attachments: AttachmentStore? = nil,
    relay: PushRelaySender? = nil,
    defaultHostName: String? = nil,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    directory = config.dataDirectory
    supportsSearch = config.keeper?.only != true && !config.isolatedZmx
    // The name without config.json's `hostName`: the same default `HostConfig.load` used. Tests pass their own.
    self.defaultHostName = defaultHostName
      ?? HostConfig.defaultHostName(remembered: HostNameMemory(directory: config.dataDirectory).read())
    self.environment = environment
    self.registry = registry
    self.devices = devices
    self.hostStatus = hostStatus
    self.keepAwake = keepAwake
    self.push = push
    self.limitPush = limitPush
    self.attachments = attachments
    self.relay = relay
    self.now = now
    live = Live(
      hostName: config.hostName,
      pushEnabled: config.pushEnabled && push != nil,
      pushDone: config.pushDone,
      pushPreview: config.pushPreview,
      pushLimits: config.pushLimits,
      pushCI: config.pushCI,
      agentSessionSearch: config.agentSessionSearch,
      githubLookups: environment.githubLookups?.isAllowed ?? false,
      pushRelay: config.pushRelay,
      njunisEnabled: config.njunis != nil,
      attachmentRetentionDays: config.attachmentRetentionDays,
      keepAwakeMode: config.keepAwakeMode,
      notificationPreferences: config.notificationPreferences
    )
  }

  public var canRestart: Bool {
    environment.restart != nil
  }

  // MARK: Read

  /// The saved settings, what is pending a restart, the detected tools and the paired devices.
  public func snapshot(deviceId: String) async -> HostSettings {
    let saved = savedValues()
    let pending = HostSettingKey.all.filter { key in
      switch key {
      case HostSettingKey.pushEnabled: saved.pushEnabled != live.pushEnabled
      case HostSettingKey.njunisEnabled: saved.njunisEnabled != live.njunisEnabled
      case HostSettingKey.agentSessionSearch: saved.agentSessionSearch != live.agentSessionSearch
      case HostSettingKey.pushRelay: saved.pushRelay != live.pushRelay
      default: false
      }
    }
    let devices = await devices.list().map { record in
      PairedDeviceInfo(
        id: record.id,
        name: String(record.name.prefix(64)),
        pairedAt: record.pairedAt,
        hasPush: record.pushToken != nil || record.pushRelay != nil,
        isThisDevice: record.id == deviceId
      )
    }
    return await HostSettings(
      hostName: saved.hostName,
      pushEnabled: saved.pushEnabled,
      pushDone: saved.pushDone,
      pushPreview: saved.pushPreview,
      pushLimits: saved.pushLimits,
      njunisEnabled: saved.njunisEnabled,
      pushCI: saved.pushCI,
      agentSessionSearch: supportsSearch ? saved.agentSessionSearch : nil,
      githubLookups: environment.githubLookups == nil ? nil : saved.githubLookups,
      githubLookupsUndecided: environment.githubLookups == nil ? nil : githubUndecided(),
      restartPending: pending,
      canRestart: canRestart,
      tools: tools(njunisEnabled: saved.njunisEnabled),
      devices: devices,
      asOf: now(),
      attachmentRetentionDays: saved.attachmentRetentionDays,
      pushRelay: saved.pushRelay,
      pushDirectAvailable: environment.apnsKeysPresent(),
      machine: environment.machine?(environment.githubLookups?.isAllowed),
      liveActivityAvailable: live.pushEnabled && !live.pushRelay,
      keepAwakeMode: saved.keepAwakeMode,
      notificationPreferences: saved.notificationPreferences,
      njunisInstallSupported: environment.njunisInstaller != nil ? true : nil
    )
  }

  /// config.json's values for the allow-listed keys, defaults for missing ones. An unreadable file reads as
  /// the running values, so the phone never shows settings the host does not have.
  func savedValues() -> Live {
    guard let file = try? HostSettingsFile.read(directory: directory) else { return live }
    return Live(
      hostName: file.hostName ?? defaultHostName,
      pushEnabled: file.pushEnabled ?? false,
      pushDone: file.pushDone ?? false,
      pushPreview: file.pushPreview ?? true,
      pushLimits: file.pushLimits ?? false,
      pushCI: file.pushCI ?? true,
      agentSessionSearch: file.agentSessionSearch ?? false,
      githubLookups: file.githubLookups ?? false,
      pushRelay: file.pushRelay ?? false,
      njunisEnabled: file.njunis?.enabled ?? false,
      attachmentRetentionDays: file.retentionDays,
      keepAwakeMode: file.keepAwakeMode ?? .off,
      notificationPreferences: (file.notificationPreferences ?? .default).sanitized()
    )
  }

  /// The user never answered (no `githubLookups` in a readable config.json) and `gh` is installed. An unreadable
  /// file is not treated as unanswered, so the phone does not ask about a file it cannot see.
  private func githubUndecided() -> Bool {
    guard environment.githubCLI, let file = try? HostSettingsFile.read(directory: directory) else { return false }
    return file.githubLookups == nil
  }

  // MARK: Write settings

  /// Validates and saves `changes`, then applies the live ones. Returns the keys that were written.
  @discardableResult
  public func update(_ changes: [SettingChange]) async throws -> [String] {
    let valid = try HostSettingsFile.validate(changes)
    try HostSettingsFile.write(valid, directory: directory)
    for change in valid {
      await applyChange(change)
    }
    await applyLive()
    return valid.map(\.key)
  }

  private func applyChange(_ change: SettingChange) async {
    switch change.value {
    case let .bool(flag): await applyBoolChange(change.key, flag)
    case let .string(text): applyStringChange(change.key, text)
    }
  }

  private func applyBoolChange(_ key: String, _ flag: Bool) async {
    switch key {
    case HostSettingKey.pushDone: live.pushDone = flag
    case HostSettingKey.pushPreview: live.pushPreview = flag
    case HostSettingKey.pushLimits: live.pushLimits = flag
    case HostSettingKey.pushCI: live.pushCI = flag
    case HostSettingKey.githubLookups where environment.githubLookups != nil:
      live.githubLookups = flag
      await environment.githubLookups?.set(flag)
    // Push can be muted and unmuted live only while this run built a notifier (APNs keys loaded at start).
    case HostSettingKey.pushEnabled where push != nil: live.pushEnabled = flag
    default: break
    }
  }

  private func applyStringChange(_ key: String, _ text: String) {
    switch key {
    case HostSettingKey.hostName: live.hostName = text
    case HostSettingKey.attachmentRetentionDays:
      live.attachmentRetentionDays = Int(text) ?? live.attachmentRetentionDays
    case HostSettingKey.keepAwakeMode:
      if let mode = KeepAwakeMode(rawValue: text) {
        live.keepAwakeMode = mode
      }
    case HostSettingKey.notificationPreferences:
      if let preferences = NotificationPreferences.validateSettingValue(text) {
        live.notificationPreferences = preferences
      }
    default: break
    }
  }

  /// The label remembered from before TAM-207, resolved after startup (`HostRuntime`). It becomes the default name,
  /// and the live name only while the hostname fallback still is the live name: an explicit `hostName` in
  /// config.json, or a rename since startup, always wins.
  public func adoptResolvedDefault(_ label: String) async {
    let fallback = defaultHostName
    defaultHostName = label
    let explicit = (try? HostSettingsFile.read(directory: directory))?.hostName
    guard explicit == nil, live.hostName == fallback, label != fallback else { return }
    live.hostName = label
    await applyLive()
  }

  private func applyLive() async {
    await attachments?.setRetention(days: live.attachmentRetentionDays)
    await hostStatus.setHostName(live.hostName)
    await keepAwake?.setMode(live.keepAwakeMode)
    await push?.configure(
      hostName: live.hostName, pushDone: live.pushDone, pushPreview: live.pushPreview, enabled: live.pushEnabled,
      pushCI: live.pushCI
    )
    await push?.setNotificationPreferences(live.notificationPreferences)
    await limitPush?.configure(
      hostName: live.hostName, pushPreview: live.pushPreview, enabled: live.pushEnabled && live.pushLimits
    )
  }
}

// MARK: - Devices and restart

extension HostSettingsService {
  /// Removes any armed one-shot Done ping matching `sessionID`, persisting the updated preferences.
  public func consumeNotifyOnceDone(matching sessionID: String) async {
    let hadMatch = live.notificationPreferences.notifyOnceDoneSessionIds.contains {
      NotificationPreferences.matchesSessionIdentifier($0, sessionId: sessionID)
    }
    guard hadMatch else { return }
    var updated = live.notificationPreferences.sanitized()
    updated.notifyOnceDoneSessionIds.removeAll {
      NotificationPreferences.matchesSessionIdentifier($0, sessionId: sessionID)
    }
    guard let encoded = updated.encodedSettingValue() else { return }
    _ = try? await update([SettingChange(key: HostSettingKey.notificationPreferences, value: .string(encoded))])
  }

  /// Unpairs a device. False when there is no such device. Its relay registration, if any, is deleted at the
  /// relay too (best effort), so the revoked phone's handle stops working there as well.
  public func revoke(deviceId: String) async throws -> Bool {
    let registration = await devices.list().first { $0.id == deviceId }?.pushRelay
    let revoked = try await devices.revoke(id: deviceId)
    if revoked, let registration, let relay {
      await relay.unregister(registration)
    }
    return revoked
  }

  /// How long an admitted restart waits, so its reply reaches the phone before the host exits.
  static let restartDelay: Duration = .milliseconds(300)

  /// Schedules the host's own service restart for an admitted request: at most once per host run, after
  /// `delay`, and only while the requesting device is still paired. Throws `notSupported` when it cannot.
  func scheduleRestart(requestedBy deviceId: String, after delay: Duration = restartDelay) throws {
    guard environment.restart != nil else {
      throw WireError(
        code: .notSupported,
        message: "This tamok-host does not run as a service. Restart it on the Mac."
      )
    }
    guard !restartScheduled else { return }
    restartScheduled = true
    Task {
      do { try await Task.sleep(for: delay) } catch { return }
      await self.runScheduledRestart(requestedBy: deviceId)
    }
  }

  private func runScheduledRestart(requestedBy deviceId: String) async {
    guard await devices.contains(id: deviceId), let restart = environment.restart else {
      restartScheduled = false
      return
    }
    await restart()
  }
}
