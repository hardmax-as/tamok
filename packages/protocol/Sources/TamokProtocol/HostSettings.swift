import Foundation

// MARK: - Host settings from the phone (TAM-50)

// The client frames (Protocol.swift), each answered with exactly one `writeResult` (`notSupported` from an
// older host); the answer frame, when there is one, comes first:
// - `readSettings`: `settings`. A read: not audited.
// - `updateSettings`: allow-listed keys (`HostSettingKey`) into config.json, every other key kept; one unknown
//   key or wrong type refuses the whole change. Audited; answered with `settings`.
// - `planHooks`: a dry run of installing or removing Tamok's hooks, answered with `hookPlan`. Writes nothing.
// - `applyHooks`: applies a plan from `planHooks` (the second tap). Audited; answered with `settings`.
// - `restartHost`: restarts tamok-host's own service so saved settings take effect; never an agent. Audited.
// - `revokeDevice`: unpairs a device; its token stops working. Audited; answered with `settings`.

/// The keys of `config.json` the phone may change. The host refuses every other key: ports, the identity
/// allow-list, APNs key locations and hook timeouts stay a file edit on the Mac.
public enum HostSettingKey {
  public static let pushEnabled = "pushEnabled"
  public static let pushDone = "pushDone"
  public static let pushPreview = "pushPreview"
  public static let pushLimits = "pushLimits"
  public static let pushCI = "pushCI"
  /// Push through the Hardmax push relay instead of this Mac's own APNs key (TAM-147, docs/PUSH-RELAY.md).
  /// Takes effect after tamok-host restarts. Older hosts refuse the key.
  public static let pushRelay = "pushRelay"
  /// Enables the local transcript index after a host restart.
  public static let agentSessionSearch = "agentSessionSearch"
  /// Lets the host ask GitHub (through `gh` on the Mac) about each session's branch for pull request badges
  /// and details. Off until the user turns it on. Older hosts refuse the key.
  public static let githubLookups = "githubLookups"
  public static let njunisEnabled = "njunis.enabled"
  public static let hostName = "hostName"
  /// Days before uploaded attachments are deleted (TAM-25), as a string: one of `attachmentRetentionChoices`;
  /// "0" keeps them. Older hosts refuse the key.
  public static let attachmentRetentionDays = "attachmentRetentionDays"
  /// Opt-in Keep Awake mode (`KeepAwakeMode.rawValue`, TAM-243). Older hosts refuse the key.
  public static let keepAwakeMode = "keepAwakeMode"
  /// Granular notification tiers, per-event priorities, and mute lists (`NotificationPreferences` JSON, TAM-255).
  public static let notificationPreferences = "notificationPreferences"

  /// Keys accepted by the settings API.
  public static let all = [
    pushEnabled, pushPreview, pushDone, pushLimits, pushCI, pushRelay, njunisEnabled, hostName,
    attachmentRetentionDays, githubLookups, agentSessionSearch, keepAwakeMode, notificationPreferences,
  ]
  /// Keys whose value is a string; the rest are booleans.
  public static let stringKeys: Set<String> = [
    hostName, attachmentRetentionDays, keepAwakeMode, notificationPreferences,
  ]
  /// The retention choices in days, in the order the app shows them; 0 keeps attachments.
  public static let attachmentRetentionChoices = [1, 7, 30, 0]
  public static let defaultAttachmentRetentionDays = 7
  public static let maxHostNameCharacters = 64
}

/// A value for one allow-listed key.
public enum SettingValue: Codable, Equatable, Hashable, Sendable {
  case bool(Bool)
  case string(String)
}

/// One change the user made on the phone. `key` is a string on purpose: the host checks it against
/// `HostSettingKey.all` and answers an unknown one with an error, instead of failing to decode the frame.
public struct SettingChange: Codable, Equatable, Hashable, Sendable {
  public var key: String
  public var value: SettingValue

  public init(key: String, value: SettingValue) {
    self.key = key
    self.value = value
  }
}

/// A tool the host looked for: an agent's hooks, a terminal multiplexer, or an optional integration.
public struct DetectedTool: Codable, Equatable, Hashable, Identifiable, Sendable {
  public enum Kind: String, Codable, Equatable, Hashable, Sendable {
    /// Claude Code or Codex hooks, which the phone can install and remove.
    case agentHooks
    /// A session source: zmx, herdr, tmux, plain terminals, and whatever adapters the host has.
    case terminal
    /// An optional integration (Njunis earnings).
    case integration
    /// How the phone reaches the Mac (Tailscale). Only in `HostSettings.machine`.
    case network
    /// A command-line tool the host uses (the GitHub CLI). Only in `HostSettings.machine`.
    case developerTool
    /// An agent's command-line program whose sessions Tamok reads (OpenCode). Only in `HostSettings.machine`.
    case agent
    /// A kind this app version does not know. Decoding never fails on a new value.
    case unknown

    public init(from decoder: any Decoder) throws {
      let raw = try decoder.singleValueContainer().decode(String.self)
      self = Kind(rawValue: raw) ?? .unknown
    }
  }

  public enum State: String, Codable, Equatable, Hashable, Sendable {
    /// In use now: hooks installed, the multiplexer runs and is read, the integration answers.
    case connected
    /// Not on this Mac.
    case notInstalled
    /// Installed but not running, so there is nothing to read yet (tmux with no server).
    case available
    /// Installed, but the user must allow access first (kitty remote control, cmux).
    case needsOptIn
    /// Hooks from an older Tamok, or only some of them: install again.
    case needsUpdate
    /// Installed and reachable, but turned off in the host's settings (Njunis).
    case off
  }

  /// Stable id: "claude-hooks", "codex-hooks", a source id ("zmx", "tmux", …) or "njunis".
  public var id: String
  public var name: String
  public var kind: Kind
  public var state: State
  /// One line on how to install, start or opt in. Nil when nothing needs doing.
  public var hint: String?

  public init(id: String, name: String, kind: Kind, state: State, hint: String? = nil) {
    self.id = id
    self.name = name
    self.kind = kind
    self.state = state
    self.hint = hint
  }
}

/// A paired device as the phone may see it: no token, no push token, no key.
public struct PairedDeviceInfo: Codable, Equatable, Hashable, Identifiable, Sendable {
  public var id: String
  public var name: String
  public var pairedAt: Date
  /// The device registered for notifications.
  public var hasPush: Bool
  /// The device that asked.
  public var isThisDevice: Bool

  public init(id: String, name: String, pairedAt: Date, hasPush: Bool, isThisDevice: Bool) {
    self.id = id
    self.name = name
    self.pairedAt = pairedAt
    self.hasPush = hasPush
    self.isThisDevice = isThisDevice
  }
}

/// The host's settings and what it found on the Mac, answered to `ClientFrame.readSettings` and after
/// every settings write.
public struct HostSettings: Codable, Equatable, Sendable {
  /// The values saved in config.json (or the defaults), not necessarily the running ones: see
  /// `restartPending`.
  public var hostName: String
  public var pushEnabled: Bool
  public var pushDone: Bool
  public var pushPreview: Bool
  public var pushLimits: Bool
  public var pushCI: Bool?
  /// Saved relay mode (TAM-147); nil from hosts that predate it (the app then hides the setting).
  public var pushRelay: Bool?
  /// Whether this Mac holds Hardmax's APNs keys in its Keychain, so it can push without the relay. Nil when the
  /// host cannot tell.
  public var pushDirectAvailable: Bool?
  /// True when this host can send count updates through its running direct APNs sender.
  public var liveActivityAvailable: Bool?
  public var njunisEnabled: Bool
  /// Saved session indexing preference. Older and isolated hosts omit this switch.
  public var agentSessionSearch: Bool?
  /// Pull request lookups through GitHub (`HostSettingKey.githubLookups`). Nil from older hosts: the app hides
  /// the setting.
  public var githubLookups: Bool?
  /// True while the user has never answered whether this host may ask GitHub, and the Mac has `gh`; the app
  /// asks once. Nil or false otherwise.
  public var githubLookupsUndecided: Bool?
  /// Days before attachments are deleted, 0 keeps them (TAM-25). Nil from older hosts: the app hides the setting.
  public var attachmentRetentionDays: Int?
  /// Keys whose saved value differs from the running one and take effect only after tamok-host restarts.
  public var restartPending: [String]
  /// The host can restart its own service (it runs under launchd, which starts it again). Agents are never
  /// restarted.
  public var canRestart: Bool
  public var tools: [DetectedTool]
  /// The Mac's own tools for onboarding: Tailscale, the GitHub CLI and agent programs without hooks (OpenCode). Their
  /// kinds are newer than those in `tools`, so they travel in their own field, which older apps skip. Nil from older
  /// hosts.
  public var machine: [DetectedTool]?
  public var devices: [PairedDeviceInfo]
  /// Opt-in Keep Awake mode (TAM-243); nil from older hosts.
  public var keepAwakeMode: KeepAwakeMode?
  /// Granular notification tiers, per-event priority, and mute lists (TAM-255); nil from older hosts.
  public var notificationPreferences: NotificationPreferences?
  /// True when this host can install and connect Njunis on an explicit user tap (TAM-152). Nil from older hosts.
  public var njunisInstallSupported: Bool?
  public var asOf: Date

  public init(
    hostName: String,
    pushEnabled: Bool,
    pushDone: Bool,
    pushPreview: Bool,
    pushLimits: Bool,
    njunisEnabled: Bool,
    pushCI: Bool? = nil,
    agentSessionSearch: Bool? = nil,
    githubLookups: Bool? = nil,
    githubLookupsUndecided: Bool? = nil,
    restartPending: [String] = [],
    canRestart: Bool = false,
    tools: [DetectedTool] = [],
    devices: [PairedDeviceInfo] = [],
    asOf: Date,
    attachmentRetentionDays: Int? = nil,
    pushRelay: Bool? = nil,
    pushDirectAvailable: Bool? = nil,
    machine: [DetectedTool]? = nil,
    liveActivityAvailable: Bool? = nil,
    keepAwakeMode: KeepAwakeMode? = nil,
    notificationPreferences: NotificationPreferences? = nil,
    njunisInstallSupported: Bool? = nil
  ) {
    self.machine = machine
    self.attachmentRetentionDays = attachmentRetentionDays
    self.pushRelay = pushRelay
    self.pushDirectAvailable = pushDirectAvailable
    self.liveActivityAvailable = liveActivityAvailable
    self.keepAwakeMode = keepAwakeMode
    self.notificationPreferences = notificationPreferences
    self.njunisInstallSupported = njunisInstallSupported
    self.hostName = hostName
    self.pushEnabled = pushEnabled
    self.pushDone = pushDone
    self.pushPreview = pushPreview
    self.pushLimits = pushLimits
    self.pushCI = pushCI
    self.agentSessionSearch = agentSessionSearch
    self.githubLookups = githubLookups
    self.githubLookupsUndecided = githubLookupsUndecided
    self.njunisEnabled = njunisEnabled
    self.restartPending = restartPending
    self.canRestart = canRestart
    self.tools = tools
    self.devices = devices
    self.asOf = asOf
  }

  /// The boolean value of an allow-listed key, nil for `hostName` and unknown keys.
  public func bool(_ key: String) -> Bool? {
    switch key {
    case HostSettingKey.pushEnabled: pushEnabled
    case HostSettingKey.pushDone: pushDone
    case HostSettingKey.pushPreview: pushPreview
    case HostSettingKey.pushLimits: pushLimits
    case HostSettingKey.pushCI: pushCI
    case HostSettingKey.pushRelay: pushRelay
    case HostSettingKey.agentSessionSearch: agentSessionSearch
    case HostSettingKey.githubLookups: githubLookups
    case HostSettingKey.njunisEnabled: njunisEnabled
    default: nil
    }
  }

  /// Applies one change to the in-memory copy (the demo host and optimistic UI use it). Unknown keys and
  /// wrong value types change nothing and return false.
  @discardableResult
  public mutating func apply(_ change: SettingChange) -> Bool {
    switch change.value {
    case let .bool(value): apply(bool: value, to: change.key)
    case let .string(value): apply(string: value, to: change.key)
    }
  }

  private mutating func apply(bool value: Bool, to key: String) -> Bool {
    switch key {
    case HostSettingKey.pushEnabled: pushEnabled = value
    case HostSettingKey.pushDone: pushDone = value
    case HostSettingKey.pushPreview: pushPreview = value
    case HostSettingKey.pushLimits: pushLimits = value
    case HostSettingKey.pushCI: pushCI = value
    case HostSettingKey.pushRelay: pushRelay = value
    case HostSettingKey.agentSessionSearch: agentSessionSearch = value
    case HostSettingKey.githubLookups:
      githubLookups = value
      githubLookupsUndecided = false
    case HostSettingKey.njunisEnabled: njunisEnabled = value
    default: return false
    }
    return true
  }

  private mutating func apply(string value: String, to key: String) -> Bool {
    switch key {
    case HostSettingKey.hostName: hostName = value
    case HostSettingKey.attachmentRetentionDays:
      guard let days = Int(value), HostSettingKey.attachmentRetentionChoices.contains(days) else { return false }
      attachmentRetentionDays = days
    default:
      return applyExtendedString(value, to: key)
    }
    return true
  }
}

// MARK: - Hook install and uninstall from the phone

/// What installing or removing Tamok's hooks would change, file by file, before anything is written. The
/// phone shows it and sends `ClientFrame.applyHooks` with `id` only on a second tap; the host refuses the
/// plan when it expired or the files changed since.
public struct HookPlan: Codable, Equatable, Identifiable, Sendable {
  public enum Action: String, Codable, Equatable, Hashable, Sendable {
    case install
    case uninstall
  }

  public var id: String
  public var action: Action
  public var files: [HookFileChange]
  public var expiresAt: Date

  public init(id: String, action: Action, files: [HookFileChange], expiresAt: Date) {
    self.id = id
    self.action = action
    self.files = files
    self.expiresAt = expiresAt
  }

  /// False when every file already is as the action wants it.
  public var changesAnything: Bool {
    files.contains { $0.change != .unchanged }
  }
}

/// One hooks file in a `HookPlan`.
public struct HookFileChange: Codable, Equatable, Hashable, Sendable {
  public enum Change: String, Codable, Equatable, Hashable, Sendable {
    /// The file does not exist yet and would be created.
    case create
    /// The file would be rewritten after a timestamped backup; other tools' hooks stay as they are.
    case modify
    case unchanged
  }

  /// "claude" or "codex".
  public var agent: String
  /// The file, with the home directory shown as `~`.
  public var path: String
  public var change: Change
  /// Hook events that would gain a Tamok handler.
  public var eventsAdded: [String]
  /// Hook events whose Tamok handler would be removed.
  public var eventsRemoved: [String]
  /// Where the current file is copied first (`<file>.tamok-backup-<time>`), for `modify`.
  public var backupPath: String?

  public init(
    agent: String,
    path: String,
    change: Change,
    eventsAdded: [String] = [],
    eventsRemoved: [String] = [],
    backupPath: String? = nil
  ) {
    self.agent = agent
    self.path = path
    self.change = change
    self.eventsAdded = eventsAdded
    self.eventsRemoved = eventsRemoved
    self.backupPath = backupPath
  }
}
