import Foundation
import TamokProtocol

/// Host settings. Defaults, then `config.json` in the data directory, then explicit overrides
/// (CLI flags, tests). Holds no secrets.
public struct HostConfig: Sendable, Equatable {
  public static let defaultPort = 47800

  /// Enable the local transcript search index through config.json.
  public var agentSessionSearch = false
  /// TCP port on 127.0.0.1. `tailscale serve` proxies the tailnet to it. 0 picks a free port (tests).
  public var port: Int
  /// `port` is the bundled service's remembered port rather than one the user asked for: if it is taken by the time
  /// the server binds, the server takes any free port instead of failing (TAM-129).
  public var fallsBackToAnyPort = false
  struct KeeperObservation: Equatable, Sendable {
    let directory: String
    let only: Bool
    var extraDirectories: [String] = []
    var resumeRules: [KeeperResumeRule] = []
    var start: KeeperStart?
    var managedSend = false
    var rawKeys = false
    var sizeDevices: Set<String> = []
  }

  var terminalDevices: Set<String> = []
  var isolatedZmx = false
  var keeper: KeeperObservation?
  /// Where devices.json, pairing-codes.json and audit.jsonl live. Created with mode 0700.
  public var dataDirectory: URL
  /// Tailscale logins (`Tailscale-User-Login`) allowed to pair and connect. Empty allows any identity
  /// header value, but a present header must still match when the list is not empty.
  public var allowedTailscaleLogins: [String]
  /// Refuse /v1/pair and /v1/ws when `Tailscale-User-Login` is missing. Defaults to true when an
  /// allow-list is configured, so only requests that came through `tailscale serve` are accepted.
  public var requireTailscaleIdentity: Bool
  /// How long a Claude Code `PermissionRequest` hook is held waiting for the phone. Must stay well under
  /// the hook's own timeout (600 s default) so Claude never waits on Tamok longer than this.
  public var hookHoldTimeout: Duration
  /// Hold Claude permission hooks even when no phone can answer (no client connected, no push token).
  /// Off by default: background subagents show their dialog only after the hook answers, so holding
  /// with nobody listening would stall them at the Mac for `hookHoldTimeout`.
  public var holdHooksWhenUnreachable: Bool = false
  /// Interrupt and send (TAM-17): how long to wait after Esc for the agent to stop before the text is sent
  /// anyway (5 s default).
  public var interruptWait: Duration = .seconds(5)
  /// What one client's outbox may hold before the connection is closed (a reader that cannot keep up).
  var outboxBudget = Outbox.Budget.standard
  /// How often every source is re-discovered even without change ticks.
  public var refreshInterval: Duration
  /// Polling interval for subscribed screens (minimum spacing between screen frames).
  public var screenInterval: Duration
  /// Polling interval for subscribed transcripts.
  public var transcriptInterval: Duration
  /// Name returned to paired devices, and shown in push alerts ("on <hostName>").
  public var hostName: String
  /// Set by `load` when the name is the hostname fallback and no earlier label is remembered (`HostNameMemory`).
  public var resolvesHostNameOnce = false
  /// Send APNs alerts when a session starts needing you or fails. Off unless the user turns it on
  /// (`serve --push`, `TAMOK_PUSH=1` or `"pushEnabled": true` in config.json): it sends data to Apple.
  public var pushEnabled: Bool
  /// Also push "<agent> is done" when a session goes from working to idle after at least 10 s of work.
  /// Off unless turned on (`TAMOK_PUSH_DONE=1` or `"pushDone": true` in config.json); needs `pushEnabled`.
  public var pushDone: Bool
  /// Seal the real title and body (the agent's last message or the permission prompt) into each push for
  /// the phone to decrypt (TAM-30); Apple sees only ciphertext and the generic alert. On by default when
  /// push is on; `"pushPreview": false` in config.json sends only the generic alert.
  public var pushPreview: Bool
  /// Push at 80 % and 95 % of a Claude Code or Codex usage window and when a window that reached 95 %
  /// resets (TAM-45). Off unless turned on (`TAMOK_PUSH_LIMITS=1` or `"pushLimits": true` in
  /// config.json); needs `pushEnabled`.
  public var pushLimits: Bool = false
  /// Days before uploaded attachments are deleted (TAM-25), 0 keeps them. `"attachmentRetentionDays"` in
  /// config.json, set from the phone.
  public var attachmentRetentionDays: Int = HostSettingKey.defaultAttachmentRetentionDays
  /// Opt-in macOS sleep prevention while coding agents work (TAM-243). Off by default.
  public var keepAwakeMode: KeepAwakeMode = .off
  /// Host-enforced notification tier, per-event priority, and mute lists (TAM-255).
  public var notificationPreferences: NotificationPreferences = .default
  /// Opt-in privacy-first crash reporting (TAM-257): off unless config.json says `"crashReportingEnabled": true`
  /// (consent under GDPR Art. 6(1)(a) and ekomloven § 3-15); `TAMOK_CRASH_REPORTING=0` turns it off again. No-op
  /// without a DSN.
  public var crashReportingEnabled: Bool = false
  /// CI alerts are on with push unless explicitly disabled.
  public var pushCI: Bool = true
  /// PR badges and details through GitHub (`gh`), as config.json's `"githubLookups"` says. Nil when the user
  /// never answered: lookups stay off and the phone asks once.
  public var githubLookups: Bool?
  /// Push through the Hardmax push relay instead of this Mac's own APNs key (TAM-147, docs/PUSH-RELAY.md). Off
  /// unless the user opts in (`TAMOK_PUSH_RELAY=1`, `"pushRelay": true` in config.json, or Settings on the phone):
  /// a host with the key keeps pushing directly. Needs `pushEnabled`.
  public var pushRelay: Bool = false
  /// The relay origin; `"pushRelayURL"` in config.json may pick the preview relay. Anything that is not an https
  /// origin falls back to the production relay.
  public var pushRelayOrigin: String = PushRelayOrigin.production
  /// Team, topic and Keychain locations of the APNs token keys. Holds names only, never key material.
  public var apns: APNsSettings
  /// The optional Njunis earnings integration. Nil = off, the default: the user
  /// turns it on with `tamok-host integrations njunis enable` or `"njunis": {"enabled": true}`.
  public var njunis: NjunisSettings?

  public init(
    port: Int = HostConfig.defaultPort,
    dataDirectory: URL,
    allowedTailscaleLogins: [String] = [],
    requireTailscaleIdentity: Bool? = nil,
    hookHoldTimeout: Duration = .seconds(540),
    refreshInterval: Duration = .seconds(2),
    screenInterval: Duration = .milliseconds(250),
    transcriptInterval: Duration = .seconds(1),
    hostName: String = HostConfig.defaultHostName(),
    pushEnabled: Bool = false,
    pushDone: Bool = false,
    pushPreview: Bool = true,
    apns: APNsSettings = APNsSettings(),
    njunis: NjunisSettings? = nil
  ) {
    self.port = port
    self.dataDirectory = dataDirectory
    self.allowedTailscaleLogins = allowedTailscaleLogins
    self.requireTailscaleIdentity = requireTailscaleIdentity ?? !allowedTailscaleLogins.isEmpty
    self.hookHoldTimeout = hookHoldTimeout
    self.refreshInterval = refreshInterval
    self.screenInterval = screenInterval
    self.transcriptInterval = transcriptInterval
    self.hostName = hostName
    self.pushEnabled = pushEnabled
    self.pushDone = pushDone
    self.pushPreview = pushPreview
    self.apns = apns
    self.njunis = njunis
  }

  /// `~/Library/Application Support/Tamok`, or `TAMOK_DATA_DIR` when set. The host bundled in Tamok Workspace uses
  /// its login service's folder, `~/Library/Application Support/<Workspace id>/Host` (TAM-129), so a command run from
  /// the bundle without `TAMOK_DATA_DIR` reaches that service and never creates the developer host's folder. A helper
  /// in a bundle whose identifier cannot be read throws instead of falling back to that folder.
  public static func defaultDataDirectory(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    executable: URL? = Bundle.main.executableURL
  ) throws -> URL {
    if let override = environment["TAMOK_DATA_DIR"], !override.isEmpty {
      return URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
    }
    #if os(Linux)
      let xdg = environment["XDG_DATA_HOME"].flatMap { $0.isEmpty ? nil : $0 }
        .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
        ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        .appendingPathComponent(".local/share", isDirectory: true)
      return xdg.appendingPathComponent("tamok", isDirectory: true)
    #else
      let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
      if let bundled = try BundledHelper.dataDirectory(executable: executable, support: support) {
        return bundled
      }
      return support.appendingPathComponent("Tamok", isDirectory: true)
    #endif
  }

  /// The Mac's ComputerName ("Alex's MacBook Pro", what `scutil --get ComputerName` prints), else the
  /// hostname without `.local`. `"hostName"` in config.json overrides it. Nothing here waits on the network:
  /// the hostname is read only when the ComputerName is empty, and never through reverse DNS (TAM-207).
  ///
  /// Without a ComputerName, a label remembered from an earlier start wins (`HostNameMemory`), so the name paired
  /// devices know survives the upgrade from the reverse DNS lookup.
  public static func defaultHostName(names: LocalHostNames = .system, remembered: String? = nil) -> String {
    if let computer = names.computerName(), !computer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return preferredHostName(computerName: computer, hostName: "")
    }
    if let remembered, !remembered.isEmpty {
      return remembered
    }
    let fallback = names.all().first ?? "localhost"
    return preferredHostName(computerName: nil, hostName: fallback)
  }

  /// True when the name comes from the hostname fallback and no label is remembered yet: the host then resolves
  /// the earlier label once in the background (`HostRuntime`).
  static func needsRememberedName(names: LocalHostNames, directory: URL) -> Bool {
    (names.computerName()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
      && HostNameMemory(directory: directory).read() == nil
  }

  /// The optional `config.json` in the data directory. Every field is optional.
  struct File: Codable {
    var agentSessionSearch: Bool?
    var port: Int?
    var allowedTailscaleLogins: [String]?
    var requireTailscaleIdentity: Bool?
    var keeperResumeRules: [KeeperResumeRule]?
    var hookHoldTimeoutSeconds: Int?
    var hostName: String?
    var pushEnabled: Bool?
    var pushDone: Bool?
    var pushPreview: Bool?
    var pushLimits: Bool?
    var pushCI: Bool?
    var githubLookups: Bool?
    var pushRelay: Bool?
    var pushRelayURL: String?
    var apnsTeamId: String?
    var apnsTopic: String?
    var apnsSandboxKeyId: String?
    var apnsSandboxKeychainService: String?
    var apnsProductionKeyId: String?
    var apnsProductionKeychainService: String?
    var njunis: NjunisFile?
    /// Days before uploaded attachments are deleted, as written by the phone ("7"); 0 keeps them (TAM-25).
    var attachmentRetentionDays: String?
    /// Opt-in Keep Awake mode (TAM-243).
    var keepAwakeMode: KeepAwakeMode?
    /// Granular notification tiers, priorities, and mute lists (TAM-255).
    var notificationPreferences: NotificationPreferences?
    /// Crash reporting consent (TAM-257); off when missing, no-op without a DSN.
    var crashReportingEnabled: Bool?

    /// The saved retention, or the default when missing or not one of the choices.
    var retentionDays: Int {
      attachmentRetentionDays.flatMap(Int.init).flatMap {
        HostSettingKey.attachmentRetentionChoices.contains($0) ? $0 : nil
      } ?? HostSettingKey.defaultAttachmentRetentionDays
    }
  }

  /// `"njunis": {"enabled": true, "port": 41920, "tokenPath": "~/.ait/daemon-token"}`; only `enabled` is needed.
  struct NjunisFile: Codable {
    var enabled: Bool?
    var port: Int?
    var tokenPath: String?
  }

  private mutating func configureTerminal(_ environment: [String: String], isolated: Bool) throws {
    terminalDevices = Set((environment["TAMOK_TERMINAL_DEVICES"] ?? "").split(separator: ",").map(String.init))
    if isolated {
      guard let directory = environment["ZMX_DIR"], directory.hasPrefix("/"), directory != "/" else {
        throw CocoaError(.fileReadInvalidFileName)
      }
      isolatedZmx = true
    }
  }

  /// Loads defaults and `config.json` (if present) for the given environment.
  public static func load(
    environment: [String: String] = ProcessInfo.processInfo.environment, names: LocalHostNames = .system
  ) throws -> HostConfig {
    try load(
      environment: environment, names: names, executable: Bundle.main.executableURL,
      isVerifiedKeeper: RostaAutoDiscovery.defaultVerifiedKeeper
    )
  }

  static func load(
    environment: [String: String] = ProcessInfo.processInfo.environment, names: LocalHostNames = .system,
    executable: URL? = Bundle.main.executableURL,
    isVerifiedKeeper: (String) -> Bool = RostaAutoDiscovery.defaultVerifiedKeeper
  ) throws -> HostConfig {
    let directory = try defaultDataDirectory(environment: environment, executable: executable)
    let fileURL = directory.appendingPathComponent("config.json")
    var file = File()
    if let data = try? Data(contentsOf: fileURL) {
      file = try JSONDecoder().decode(File.self, from: data)
    }
    let timeout = min(max(file.hookHoldTimeoutSeconds ?? 540, 5), 540)
    let isOn = { (name: String) in ["1", "true", "yes"].contains(environment[name]?.lowercased() ?? "") }
    var loaded = HostConfig(
      port: file.port ?? defaultPort, dataDirectory: directory,
      allowedTailscaleLogins: file.allowedTailscaleLogins ?? [],
      requireTailscaleIdentity: file.requireTailscaleIdentity,
      hookHoldTimeout: .seconds(timeout),
      hostName: file.hostName ?? defaultHostName(names: names, remembered: HostNameMemory(directory: directory).read()),
      pushEnabled: isOn("TAMOK_PUSH") || (file.pushEnabled ?? false),
      pushDone: isOn("TAMOK_PUSH_DONE") || (file.pushDone ?? false),
      pushPreview: file.pushPreview ?? true, apns: apnsSettings(from: file),
      njunis: file.njunis.flatMap { $0.enabled == true ? NjunisSettings(port: $0.port, tokenPath: $0.tokenPath) : nil }
    )
    loaded.keeper = RostaAutoDiscovery.keeperConfig(
      environment, dataDirectory: directory, executable: executable, isOn: isOn, isVerifiedKeeper: isVerifiedKeeper
    )
    loaded.keeper?.resumeRules = file.keeperResumeRules ?? []
    loaded.applyFileSettings(file, environment: environment, isOn: isOn, names: names, directory: directory)
    try loaded.configureTerminal(environment, isolated: isOn("TAMOK_ZMX_ONLY"))
    return loaded
  }

  private static func apnsSettings(from file: File) -> APNsSettings {
    let defaults = APNsSettings()
    return APNsSettings(
      teamID: file.apnsTeamId ?? defaults.teamID, topic: file.apnsTopic ?? defaults.topic,
      sandboxKey: APNsKeyReference(
        keychainService: file.apnsSandboxKeychainService ?? defaults.sandboxKey.keychainService,
        keyID: file.apnsSandboxKeyId ?? defaults.sandboxKey.keyID
      ),
      productionKey: APNsKeyReference(
        keychainService: file.apnsProductionKeychainService ?? defaults.productionKey.keychainService,
        keyID: file.apnsProductionKeyId ?? defaults.productionKey.keyID
      )
    )
  }

  private mutating func applyFileSettings(
    _ file: File, environment: [String: String], isOn: (String) -> Bool, names: LocalHostNames, directory: URL
  ) {
    agentSessionSearch = file.agentSessionSearch ?? false
    pushCI = file.pushCI ?? true
    githubLookups = file.githubLookups
    pushRelay = isOn("TAMOK_PUSH_RELAY") || (file.pushRelay ?? false)
    pushRelayOrigin = file.pushRelayURL.flatMap(PushRelayOrigin.normalized) ?? PushRelayOrigin.production
    pushLimits = isOn("TAMOK_PUSH_LIMITS") || (file.pushLimits ?? false)
    attachmentRetentionDays = file.retentionDays
    keepAwakeMode = file.keepAwakeMode ?? .off
    notificationPreferences = (file.notificationPreferences ?? .default).sanitized()
    let crashOff = ["0", "false", "no"].contains(environment["TAMOK_CRASH_REPORTING"]?.lowercased() ?? "")
    crashReportingEnabled = !crashOff && (file.crashReportingEnabled ?? false)
    resolvesHostNameOnce = file.hostName == nil && Self.needsRememberedName(names: names, directory: directory)
  }
}

/// Where the njunis daemon is, when the integration is on. Nil fields fall back to njunis's own lookup
/// (`NjunisLocation.resolve`: its env vars and config, else port 41920 and `~/.ait/daemon-token`).
public struct NjunisSettings: Sendable, Equatable {
  public var port: Int?
  public var tokenPath: String?

  public init(port: Int? = nil, tokenPath: String? = nil) {
    self.port = port
    self.tokenPath = tokenPath
  }

  /// The daemon location with these overrides applied on top of njunis's own lookup.
  public func location(base: NjunisLocation = .resolve()) -> NjunisLocation {
    var location = base
    if let port, (1 ... 65535).contains(port), let url = URL(string: "http://127.0.0.1:\(port)") {
      location.baseURL = url
    }
    if let tokenPath, !tokenPath.isEmpty {
      location.tokenPath = (tokenPath as NSString).expandingTildeInPath
    }
    return location
  }
}

/// Where one APNs token key lives in the macOS Keychain: a generic password with this service, and the
/// Key ID as account. The Key ID is also the JWT `kid`.
public struct APNsKeyReference: Sendable, Equatable {
  public var keychainService: String
  public var keyID: String

  public init(keychainService: String, keyID: String) {
    self.keychainService = keychainService
    self.keyID = keyID
  }
}

/// Hardmax AS's APNs setup (docs/OPERATIONS.md): one topic-specific token key per environment.
public struct APNsSettings: Sendable, Equatable {
  public var teamID: String
  /// The app's bundle ID; `apns-topic` for alert pushes.
  public var topic: String
  public var sandboxKey: APNsKeyReference
  public var productionKey: APNsKeyReference

  public init(
    teamID: String = "QS22KUQ4QT",
    topic: String = "com.hardmax.tamok",
    sandboxKey: APNsKeyReference = APNsKeyReference(keychainService: "tamok-apns-sandbox", keyID: "SHQKPH7K7M"),
    productionKey: APNsKeyReference = APNsKeyReference(
      keychainService: "tamok-apns-production",
      keyID: "39JQ9VUJY6"
    )
  ) {
    self.teamID = teamID
    self.topic = topic
    self.sandboxKey = sandboxKey
    self.productionKey = productionKey
  }

  /// Whether either key is in the Keychain (no read, no prompt); nil when the Keychain cannot tell.
  public func keysPresent() -> Bool? {
    let found = [sandboxKey, productionKey].map {
      SystemKeychain.contains(service: $0.keychainService, account: $0.keyID)
    }
    if found.contains(true) {
      return true
    }
    return found.contains(nil) ? nil : false
  }

  public func key(for environment: PushEnvironment) -> APNsKeyReference {
    switch environment {
    case .sandbox: sandboxKey
    case .production: productionKey
    }
  }
}
