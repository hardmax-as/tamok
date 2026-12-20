import Foundation
import TamokProtocol

/// The one place session sources are chosen. Adapters (zmx, herdr, Claude Code, Codex, ...) are added
/// here and nowhere else; the server never knows which sources exist.
public enum SourceRegistration {
  /// A detector that registers each real adapter on `runtime` only while its tool runs: checked now, then
  /// every 15 s once started (TAM-46). The active adapters are logged by name.
  public static func detector(
    for runtime: HostRuntime,
    log: @escaping @Sendable (String) -> Void
  ) async -> SourceDetector {
    if runtime.repos != nil, runtime.config.keeper?.only != true {
      await runtime.server.starts.detectInstalledAgents()
    }
    let detector = SourceDetector(
      registry: runtime.registry,
      probes: probes(for: runtime.config, audit: runtime.audit, repos: runtime.repos),
      log: log
    )
    await detector.check()
    return detector
  }

  static func probes(for config: HostConfig, audit: AuditLog? = nil, repos: RepoCatalogSource? = nil) -> [SourceProbe] {
    if config.isolatedZmx {
      return probes().filter { $0.id == "zmx" }
    }
    guard let keeper = config.keeper else { return probes(repos: repos) }
    let claimed = SharedValue<Set<String>>([])
    let probe = keeperProbe(keeper, terminalDevices: config.terminalDevices, audit: audit, claimed: claimed)
    return keeper.only ? [probe] : probes(repos: repos, claimed: claimed) + [probe]
  }

  /// Every real adapter with its "installed and running" check. Each source only reads until a paired
  /// client taps a write (docs/CLAUDE.md); they share one set of Claude Code and Codex readers.
  public static func probes(repos: RepoCatalogSource? = nil) -> [SourceProbe] {
    probes(repos: repos, claimed: nil)
  }

  static func probes(
    repos: RepoCatalogSource? = nil,
    claimed: SharedValue<Set<String>>?
  ) -> [SourceProbe] {
    let runner = ProcessCommandRunner()
    let claude = ClaudeCodeEnricher(runner: runner)
    let codex = CodexEnricher()
    let gemini = GeminiEnricher()
    let worktrees = WorktreeResolver(runner: runner)
    let tmuxPath = ExecutableLocator.find("tmux")
    let herdrSocket = HerdrSocketTransport.defaultSocketPath()
    let context = TerminalProbeContext(
      runner: runner, claude: claude, codex: codex, gemini: gemini, worktrees: worktrees,
      claimed: claimed ?? SharedValue([])
    )
    return [
      zmxProbe(context),
      SourceProbe(
        id: "herdr",
        isActive: { herdrInstalled() && UnixSocket.isListening(herdrSocket) },
        isInstalled: herdrInstalled,
        hint: "Start herdr and Tamok picks it up.",
        make: { HerdrSource(claude: claude, codex: codex, gemini: gemini, worktrees: worktrees) }
      ),
      SourceProbe(
        id: "tmux",
        isActive: { tmuxPath != nil && !UnixSocket.listening(in: TmuxParsers.socketDirectory()).isEmpty },
        isInstalled: { tmuxPath != nil }, hint: "Start tmux and Tamok picks it up.",
        make: {
          TmuxSource(
            configuration: .init(
              tmuxPath: tmuxPath ?? "/usr/bin/false",
              programStatus: tmuxPath.map { TmuxControlFollower(tmuxPath: $0) }
            ),
            runner: runner, claude: claude, codex: codex, gemini: gemini, worktrees: worktrees
          )
        }
      ),
    ] + terminalProbes(context) + [
      OrcaSource.probe(context, repos: repos),
      plainTerminalProbe(context),
      PiSessionSource.probe(repos: repos),
      OpenCodeSource.probe,
    ]
  }

  static func herdrInstalled() -> Bool {
    ExecutableLocator.find("herdr") != nil || FileManager.default.fileExists(atPath: "/Applications/Herdr.app")
  }

  /// PR badges from the GitHub CLI when it is installed (read-only `gh pr view`), only while `lookups` is on;
  /// none in fixture mode.
  public static func pullRequests(fixtures: Bool, lookups: GitHubLookups) -> PullRequestProvider? {
    guard !fixtures, let gh = PullRequestProvider.findGh() else { return nil }
    return PullRequestProvider(runner: ProcessCommandRunner(), lookups: lookups, ghPath: gh)
  }

  /// Both integration readers use the configured loopback daemon, or the fixture transport.
  static func njunisClient(fixtures: Bool, settings: NjunisSettings?) -> NjunisClient? {
    if fixtures {
      return FixtureNjunisTransport.client()
    }
    return settings.map { NjunisClient(location: $0.location()) }
  }

  public static func usageLimits(fixtures: Bool, njunis: NjunisSettings? = nil) -> UsageLimitsSource {
    let client = njunisClient(fixtures: fixtures, settings: njunis)
    if fixtures {
      return UsageLimitsSource(client: client) { FixtureDemo.usageLimits(now: $0) }
    }
    return UsageLimitsSource.files(client: client)
  }

  /// Repositories and folders (TAM-22): the agents' session files and SupaCode's list, read-only, or the fixture
  /// catalog in fixture mode.
  public static func repoCatalog(fixtures: Bool) -> RepoCatalogSource {
    fixtures ? FixtureDemo.repoSource() : RepoCatalogSource.local()
  }

  /// The Changes tab (TAM-23) on the user's real worktrees, with pull request details from `gh` when it is
  /// installed (read-only `gh pr view`) and `lookups` is on.
  public static func changes(lookups: GitHubLookups) -> ChangesService {
    let runner = ProcessCommandRunner()
    return ChangesService(
      runner: runner,
      pullRequests: PullRequestProvider.findGh().map {
        PullRequestDetailCache(runner: runner, lookups: lookups, ghPath: $0)
      }
    )
  }

  /// The optional Njunis earnings integration: a fake daemon in fixture mode, the
  /// real one only when the user turned it on (`config.njunis`), else none.
  public static func earnings(config: HostConfig, fixtures: Bool) -> EarningsSource? {
    if fixtures, ProcessInfo.processInfo.environment["TAMOK_FIXTURE_NO_EARNINGS"] == "1" {
      return nil
    }
    return njunisClient(fixtures: fixtures, settings: config.njunis).map { EarningsSource(client: $0) }
  }
}

/// Wires config, stores, broker, registry and server together for one `serve` run.
public struct HostRuntime: Sendable {
  public let config: HostConfig
  public let devices: DeviceStore
  public let audit: AuditLog
  public let broker: PermissionBroker
  public let registry: SessionRegistry
  public let server: HostServer
  /// Present only when push is turned on (`config.pushEnabled`) and an APNs client was given.
  public let push: PushNotifier?
  /// The njunis earnings poller, or nil when not wanted (`SourceRegistration.earnings`).
  public let earnings: EarningsSource?
  /// The Mac's name and power for the connection pill (TAM-21).
  public let hostStatus: HostStatusSource
  /// Opt-in macOS sleep prevention while coding agents work (TAM-243).
  public let keepAwake: KeepAwakeController
  /// PR badges for inbox rows (TAM-32), or nil (fixture mode, tests, no `gh`).
  public let pullRequests: PullRequestProvider?
  /// E2E controls; present only for `serve --fixtures` (`FixtureControl`).
  public let fixtures: FixtureControl?
  /// Today's agent figures from status transitions (TAM-49), kept in the data directory.
  public let today: TodayTracker
  /// Usage limits (TAM-45), or nil (tests; `SourceRegistration.usageLimits`).
  public let limits: UsageLimitsSource?
  /// The usage-limit pushes: built whenever push is on, sending only while `config.pushLimits` is on.
  public let limitPush: UsageLimitNotifier?
  /// Repositories and folders for the app's "By folder" view (TAM-22), or nil (tests).
  public let repos: RepoCatalogSource?
  /// Settings from the phone (TAM-50); nil without a settings environment.
  public let settings: HostSettingsService?
  /// Uploaded attachments (TAM-25); `run` deletes old ones hourly, as the retention setting says.
  public let attachments: AttachmentStore
  /// Host-local scheduled automations and optional `gh` watchers (TAM-249).
  public var automations: AutomationScheduler {
    server.automations
  }

  /// Asks the allocator for free pages back once startup work is done and whenever the last client leaves.
  public let memoryTrim: HostMemoryTrim

  private let purgeTask = PurgeTask()

  public init(
    config: HostConfig,
    clock: any Clock<Duration> = .continuous,
    pushClient: APNsClient? = nil,
    pushRelay: PushRelaySender? = nil,
    earnings: EarningsSource? = nil,
    pullRequests: PullRequestProvider? = nil,
    fixtures: FixtureControl? = nil,
    previewKeys: (any DevicePreviewKeys)? = nil,
    limits: UsageLimitsSource? = nil,
    changes: ChangesService = ChangesService(),
    repos: RepoCatalogSource? = nil,
    agentMarks: InstalledAgentMarkSource? = nil,
    backfillFrom home: URL? = nil,
    settingsEnvironment: HostSettingsService.Environment? = nil,
    powerAssertions: any PowerAssertionBackend = IOPMPowerAssertionBackend(),
    keepAwakeDebounce: Duration = KeepAwakeController.defaultReleaseDebounce,
    automations: AutomationScheduler? = nil,
    automationsFile: URL? = nil,
    portForward: PortForwardService? = nil,
    memoryTrim: HostMemoryTrim = HostMemoryTrim()
  ) throws {
    self.repos = repos
    try SecureFile.ensureDirectory(config.dataDirectory)
    self.config = config
    self.fixtures = fixtures
    devices = DeviceStore(
      directory: config.dataDirectory, fixturePairingCode: fixtures?.code,
      previewKeys: previewKeys
    )
    audit = AuditLog(directory: config.dataDirectory)
    broker = PermissionBroker(timeout: config.hookHoldTimeout, clock: clock)
    registry = .init(broker: broker, refreshInterval: config.refreshInterval, stateDirectory: config.dataDirectory)
    let groups = InboxGroupStore(directory: config.dataDirectory)
    let statusSource = HostStatusSource(hostName: config.hostName)
    hostStatus = statusSource
    let keepAwake = Self.makeKeepAwake(
      config: config, statusSource: statusSource, backend: powerAssertions, debounce: keepAwakeDebounce, clock: clock
    )
    self.keepAwake = keepAwake
    self.pullRequests = pullRequests
    today = TodayTracker(directory: config.dataDirectory, backfillFrom: home)
    self.limits = limits
    let presence = SessionPresence()
    self.earnings = earnings
    let sender = Self.pushSender(devices: devices, client: pushClient, relay: pushRelay)
    push = Self.pushNotifier(config: config, sender: sender, presence: presence, groups: groups)
    limitPush = Self.limitNotifier(config: config, sender: sender, limits: limits)
    let attachments = AttachmentStore(
      dataDirectory: config.dataDirectory, retentionDays: config.attachmentRetentionDays
    )
    self.attachments = attachments
    let settings: HostSettingsService? = if let environment = settingsEnvironment {
      HostSettingsService(
        config: config, environment: environment, registry: registry, devices: devices, hostStatus: statusSource,
        keepAwake: keepAwake, push: push, limitPush: limitPush, attachments: attachments, relay: pushRelay
      )
    } else {
      nil
    }
    self.settings = settings
    self.memoryTrim = memoryTrim
    server = HostServer(
      config: config, clock: clock, registry: registry, broker: broker, devices: devices, audit: audit,
      presence: presence, push: push, earnings: earnings, hostStatus: statusSource, fixtures: fixtures, today: today,
      limits: limits, changes: changes, repos: repos, agentMarks: agentMarks, settings: settings,
      attachments: AttachmentService(store: attachments, changes: changes), pushRelay: pushRelay, groups: groups,
      automations: automations, automationsFile: automationsFile,
      githubLookups: settingsEnvironment?.githubLookups, portForward: portForward, memoryTrim: memoryTrim
    )
  }

  private static func makeKeepAwake(
    config: HostConfig, statusSource: HostStatusSource,
    backend: any PowerAssertionBackend, debounce: Duration, clock: any Clock<Duration>
  ) -> KeepAwakeController {
    KeepAwakeController(
      mode: config.keepAwakeMode, backend: backend, releaseDebounce: debounce, clock: clock,
      onActiveChange: { [statusSource] active in await statusSource.setKeepAwakeActive(active) }
    )
  }

  /// Direct APNs with this Mac's key, the push relay (TAM-147), or neither: then push stays off.
  static func pushSender(devices: DeviceStore, client: APNsClient?, relay: PushRelaySender?) -> PushSender? {
    client != nil || relay != nil ? PushSender(devices: devices, client: client, relay: relay) : nil
  }

  static func pushNotifier(
    config: HostConfig, sender: PushSender?, presence: SessionPresence, groups: InboxGroupStore
  ) -> PushNotifier? {
    guard config.pushEnabled, let sender else { return nil }
    return PushNotifier(
      hostName: config.hostName,
      sender: sender,
      pushDone: config.pushDone,
      pushPreview: config.pushPreview,
      pushCI: config.pushCI,
      notificationPreferences: config.notificationPreferences,
      isViewed: { await presence.isViewed($0) },
      isPinned: { await (try? groups.snapshot().pinnedSessions[$0] != nil) ?? false }
    )
  }

  /// The usage-limit pushes whenever push is on (TAM-50: `pushLimits` changes from the phone without a restart).
  static func limitNotifier(
    config: HostConfig, sender: PushSender?, limits: UsageLimitsSource?
  ) -> UsageLimitNotifier? {
    guard config.pushEnabled, let sender, limits != nil else { return nil }
    return UsageLimitNotifier(
      hostName: config.hostName,
      sender: sender,
      pushPreview: config.pushPreview,
      enabled: config.pushLimits
    )
  }

  public func register(_ sources: [any SessionSource]) async {
    for source in sources {
      await registry.register(source)
    }
  }

  /// Starts discovery and serves until cancelled. Call `shutdown()` first for a clean stop.
  public func run(onRunning: @escaping @Sendable (Int) async -> Void = { _ in }) async throws {
    try await devices.recoverPreviewKeys()
    if let pullRequests {
      await registry.use(pullRequests: pullRequests)
    }
    await registry.start()
    await keepAwake.start(registry: registry)
    await hostStatus.start()
    if config.resolvesHostNameOnce {
      // The label paired devices knew before TAM-207, resolved once off the startup path, then kept.
      // It goes through the settings owner, which keeps a rename made while the lookup ran.
      let memory = HostNameMemory(directory: config.dataDirectory)
      let fallback = config.hostName
      Task(priority: .utility) { [hostStatus, settings] in
        guard let label = await memory.resolveInBackground() else { return }
        if let settings {
          await settings.adoptResolvedDefault(label)
        } else {
          await hostStatus.setHostName(label, ifStill: fallback)
        }
      }
    }
    await push?.setOnConsumeOneShotDone { [weak settings] in await settings?.consumeNotifyOnceDone(matching: $0) }
    // After the first discovery, so sessions already waiting at startup are the baseline, not alerts.
    await push?.start(registry: registry)
    await today.start(registry: registry)
    if let limits {
      if let limitPush {
        await limits.setOnReading { await limitPush.handle($0) }
      }
      let automations = server.automations
      await limits.setNeedsActivePolling { [limitPush] in
        if let limitPush, await limitPush.enabled {
          return true
        }
        return await automations.hasEnabledRulesWithQuotaGuard()
      }
      await limits.start()
    }
    await earnings?.start()
    await repos?.start()
    await server.automations.start(registry: registry)
    await purgeTask.start(attachments)
    try await server.run(onRunning: onRunning)
  }

  /// The first part of stopping on SIGTERM or SIGINT (TAM-169): the host accepts no new connection, releases held
  /// hooks with no decision (each agent's own prompt takes over), and closes every client WebSocket with going away.
  /// Requests already being answered may still finish; `ServeShutdown` bounds how long the process waits for them.
  public func stop() async {
    await memoryTrim.stop()
    await server.automations.shutdown()
    await keepAwake.shutdown()
    server.listeners.stop()
    await broker.shutdown()
    await server.sockets.closeAll(within: .seconds(1))
  }

  /// Releases held hooks with no decision (Claude's terminal prompt keeps working) and stops discovery.
  public func shutdown() async {
    await memoryTrim.stop()
    await server.automations.shutdown()
    await keepAwake.shutdown()
    await purgeTask.stop()
    await push?.stop()
    await today.stop()
    await limits?.stop()
    await repos?.stop()
    await earnings?.stop()
    await hostStatus.stop()
    await broker.shutdown()
    await registry.stop()
  }
}

/// Deletes old attachments at start and then every hour (TAM-25).
actor PurgeTask {
  private var task: Task<Void, Never>?

  func start(_ store: AttachmentStore) {
    guard task == nil else { return }
    task = Task {
      while !Task.isCancelled {
        await store.purge()
        try? await Task.sleep(for: .seconds(3600))
      }
    }
  }

  func stop() {
    task?.cancel()
    task = nil
  }
}
