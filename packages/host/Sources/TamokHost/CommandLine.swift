import Dispatch
import Foundation
import TamokProtocol

/// `tamok-host` commands. Arguments are parsed by hand (no argument-parser dependency).
public enum TamokCommandLine {
  public static let usage = """
  usage: tamok-host serve [--port N] [--fixtures] [--push]
         tamok-host push-test [--sandbox|--production]   (one generic test alert to registered devices)
         tamok-host sim-preview <title> <body>   (scripts/sim-push: a preview sealed with the public Simulator key)
         tamok-host pair [--url https://…]   (with --url, only if that route still reaches this host)
         tamok-host serve-route publish|remove   (Tailscale Serve: only a free endpoint, or the route Tamok created)
         tamok-host local-models   (read this Mac’s local model inventory as JSON)
         tamok-host keep-awake status|off|whileWorking|always   (opt-in sleep prevention while agents work)
         tamok-host automations list|add|enable|disable|run-now|status   (local-first isolated automations)
         tamok-host hooks status|install|uninstall   (Claude Code + Codex; asks nothing, prints what it did)
         tamok-host rosta <command> [args...]   (direct local rosta session CLI; run 'rosta --help')
         tamok-host integrations njunis enable|disable|status   (optional earnings card, off by default)
         tamok-host hook claude|codex <event> --socket PATH               (installed command hook)
         tamok-host devices list
         tamok-host devices revoke <device-id>
         tamok-host --version

  Data directory: ~/Library/Application Support/Tamok (override with TAMOK_DATA_DIR). The host bundled in
  Tamok Workspace uses ~/Library/Application Support/<Workspace bundle id>/Host.
  TAMOK_TAILSCALE_CLI names the Tailscale CLI for pair and serve-route when tailscale is not on PATH.
  TAMOK_KEEPER_DIRECTORY adds status watches under a private rosta session directory.
  TAMOK_KEEPER_MANAGED_SEND=1 enables paired Send for signed hosts and opted-in managed shells.
  TAMOK_KEEPER_MANAGED_START=1 and TAMOK_KEEPER_EXECUTABLE enable signed rosta for native shell starts.
  TAMOK_KEEPER_SHELL selects /bin/bash (default) or /bin/zsh.
  TAMOK_KEEPER_ONLY_REPOSITORY scopes the rosta-only catalog to one Git repository and its worktrees.
  TAMOK_KEEPER_ONLY_DIRECTORY observes that directory alone for a scoped experiment.
  Push is off unless turned on with --push, TAMOK_PUSH=1 or "pushEnabled": true in config.json.
  "Done" pushes (working → idle after 10 s) also need TAMOK_PUSH_DONE=1 or "pushDone": true.
  Without Hardmax's APNs key, push through the Tamok push relay (opt-in, docs/PUSH-RELAY.md):
  TAMOK_PUSH_RELAY=1 or "pushRelay": true, with push on.
  """

  public enum Command: Equatable, Sendable {
    case serve(port: Int?, fixtures: Bool, push: Bool = false)
    case pushTest(PushEnvironment?)
    case simPreview(title: String, body: String)
    case pair(url: String? = nil)
    case serveRoute(String)
    case localModels
    case keepAwake(KeepAwakeMode?)
    case automations(AutomationAction)
    case devicesList
    case devicesRevoke(String)
    case hooks(String)
    case hook(String, [String])
    case rosta([String])
    case njunis(NjunisAction, json: Bool = false)
    case version
    case help
  }

  public enum NjunisAction: String, Equatable, Sendable {
    case enable
    case disable
    case status
    case install
    case openSetup = "open-setup"
  }

  public enum ParseError: Error, Equatable, Sendable {
    case invalid(String)
  }

  public static func parse(_ arguments: [String]) throws -> Command {
    if arguments.first == "rosta" {
      return .rosta(Array(arguments.dropFirst()))
    }
    if arguments.contains("--version") {
      return .version
    }
    if arguments.isEmpty || arguments.contains("--help") || arguments.contains("-h") {
      return .help
    }
    return try parseSubcommand(arguments)
  }

  /// `pair [--url https://…]` and `serve-route publish|remove`.
  static func parsePairing(_ arguments: [String]) throws -> Command {
    switch arguments {
    case ["pair"]: .pair()
    case let words
      where words.count == 3 && words[0] == "pair" && words[1] == "--url" && words[2].hasPrefix("https://"):
      .pair(url: words[2])
    case ["serve-route", "publish"], ["serve-route", "remove"]: .serveRoute(arguments[1])
    default: throw ParseError.invalid("unknown command \(arguments.joined(separator: " "))")
    }
  }

  static func parseServe(_ options: ArraySlice<String>) throws -> Command {
    var port: Int?
    var fixtures = false
    var push = false
    var rest = options
    while let argument = rest.popFirst() {
      switch argument {
      case "--fixtures":
        fixtures = true
      case "--push":
        push = true
      case "--port":
        guard let value = rest.popFirst(), let number = Int(value), (0 ... 65535).contains(number) else {
          throw ParseError.invalid("--port needs a number between 0 and 65535")
        }
        port = number
      default:
        throw ParseError.invalid("unknown option \(argument)")
      }
    }
    return .serve(port: port, fixtures: fixtures, push: push)
  }

  static func parsePushTest(_ options: ArraySlice<String>) throws -> Command {
    switch Array(options) {
    case []: .pushTest(nil)
    case ["--sandbox"]: .pushTest(.sandbox)
    case ["--production"]: .pushTest(.production)
    default: throw ParseError.invalid("push-test takes --sandbox or --production")
    }
  }

  /// Runs a command and returns the process exit code.
  public static func run(_ arguments: [String]) async -> Int32 {
    do {
      return try await execute(parse(arguments))
    } catch let ParseError.invalid(message) {
      printError("tamok-host: \(message)\n\n\(usage)")
      return 64
    } catch {
      printError("tamok-host: \(error)")
      return 1
    }
  }

  static func execute(_ command: Command) async throws -> Int32 {
    switch command {
    case .version:
      print("tamok-host \(HostInfo.version) (protocol v\(HostInfo.protocolVersion))")
    case .help:
      print(usage)
    case let .serve(port, fixtures, push):
      try await serve(port: port, fixtures: fixtures, push: push)
    case let .pushTest(environment):
      return try await pushTest(environment)
    case let .simPreview(title, body):
      guard let json = simulatorPreview(title: title, body: body) else { return 1 }
      print(json)
    case .pair, .serveRoute, .devicesList, .devicesRevoke, .localModels, .keepAwake, .automations, .rosta:
      return try await deviceCommand(command)
    case let .hooks(action):
      try hooks(action)
    case let .hook(agent, rest):
      await HookForwarder.run(agent: agent, arguments: rest)
    case let .njunis(action, json):
      return try await runNjunis(action, json: json)
    }
    return 0
  }

  static func deviceCommand(_ command: Command) async throws -> Int32 {
    switch command {
    case .localModels:
      let servers = await LocalModelSource().sample()
      try FileHandle.standardOutput.write(contentsOf: WireCoding.wireEncoder().encode(servers))
    case let .keepAwake(mode):
      try await runKeepAwake(mode)
    case let .automations(action):
      return try await runAutomations(action)
    case let .rosta(rest):
      return await RostaCommandLine.run(rest)
    case let .pair(url):
      return try await pair(url: url, environment: ProcessInfo.processInfo.environment)
    case let .serveRoute(action):
      return try await serveRoute(action, environment: ProcessInfo.processInfo.environment)
    case .devicesList:
      try await listDevices()
    case let .devicesRevoke(id):
      return try await revokeDevice(id)
    default:
      break
    }
    return 0
  }

  static func listDevices() async throws {
    let config = try HostConfig.load()
    let devices = await DeviceStore(directory: config.dataDirectory).list()
    if devices.isEmpty {
      print("No paired devices.")
    }
    for device in devices {
      print("\(device.id)  \(device.name)  paired \(device.pairedAt.formatted(.iso8601))")
    }
  }

  static func serve(port: Int?, fixtures: Bool, push: Bool) async throws {
    var config = try HostConfig.load()
    let requested = port ?? config.port
    config.port = servePort(requested, fixtures: fixtures, directory: config.dataDirectory)
    config.fallsBackToAnyPort = requested == 0 && config.port != 0
    configureServePush(&config, fixtures: fixtures, requested: push)
    let setup = await serveSources(config: config, fixtures: fixtures)
    let runtime: HostRuntime = if !fixtures, config.keeper?.only == true || config.isolatedZmx {
      try keeperOnlyRuntime(config: config)
    } else {
      try HostRuntime(
        config: config,
        pushClient: directPushClient(config), pushRelay: relayPushSender(config),
        earnings: SourceRegistration.earnings(config: config, fixtures: fixtures),
        pullRequests: SourceRegistration.pullRequests(fixtures: fixtures, lookups: setup.github),
        fixtures: setup.control,
        limits: SourceRegistration.usageLimits(fixtures: fixtures, njunis: config.njunis),
        changes: setup.changes,
        repos: SourceRegistration.repoCatalog(fixtures: fixtures),
        agentMarks: fixtures ? nil : InstalledAgentMarkSource(),
        backfillFrom: fixtures ? nil : FileManager.default.homeDirectoryForCurrentUser,
        settingsEnvironment: serveSettings(config: config, fixtures: fixtures, setup: setup),
        automationsFile: AutomationStore.fileURL(in: config.dataDirectory, fixtures: fixtures)
      )
    }
    await runtime.register(setup.sources)
    let dataDirectory = config.dataDirectory
    // Real mode: each adapter is registered only while its tool runs, re-checked every 15 s (TAM-46).
    let detector = setup.control == nil ? await SourceRegistration.detector(for: runtime) { printError($0) } : nil
    let task = Task {
      await detector?.start()
      try await runtime.run { port in
        try? HostPortRecord.write(port: port, directory: dataDirectory)
        let label = fixtures ? " (fixtures)" : ""
        printError("tamok-host \(HostInfo.version) listening on http://127.0.0.1:\(port)\(label)")
      }
    }
    // Fixture mode exits with 75 for scripts/e2e to start it again; launchd starts it again after any exit.
    exitOnRestart(setup.restart, runtime: runtime, code: fixtures ? FixtureControl.restartExitCode : 0)
    // SIGTERM (launchd, scripts/e2e) and SIGINT end the process within ServeShutdown.bound (TAM-169). Discovery,
    // push and timers end with the process; none of them keeps state that needs a stop.
    let audit = runtime.audit
    let shutdown = ServeShutdown(log: printError)
    let signalSources = shutdown.trap(
      [SIGINT, SIGTERM],
      settle: { audit.settle(within: .milliseconds(500)) },
      stop: {
        await runtime.stop()
        // Requests already being answered may finish. A connection that never sent a request keeps the server
        // waiting forever, so this wait is bounded and the exit does not depend on it.
        _ = await finishes(within: .seconds(1)) { _ = await task.result }
      }
    )
    let served = await task.result
    // Once stopping, the server may end first; the process still exits only after the audit log settles.
    await shutdown.awaitExitIfStopping()
    signalSources.forEach { $0.cancel() }
    try await reportServeFailureIfNeeded(served, config: config, fixtures: fixtures)
  }

  static func printError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
  }
}

extension TamokCommandLine {
  static func reportServeFailureIfNeeded(
    _ served: Result<Void, any Error>, config: HostConfig, fixtures: Bool
  ) async throws {
    do {
      try served.get()
    } catch {
      if !(error is CancellationError) {
        let reporter = HostCrashReporter.configured(config: config, fixtures: fixtures)
        await reporter.captureError(error, component: "serve", level: "fatal")
      }
      throw error
    }
  }

  static func configureServePush(_ config: inout HostConfig, fixtures: Bool, requested: Bool) {
    config.pushEnabled = !fixtures && (requested || config.pushEnabled)
    if fixtures {
      config.pushRelay = false
    }
  }

  /// The APNs client for `serve`, or nil (with a line on stderr saying why).
  static func loadPushClient(_ config: HostConfig) -> APNsClient? {
    // No Keychain dialog here: under launchd nobody sees it and the host would never start listening.
    guard let pushClient = makePushClient(
      config.apns,
      environments: [.sandbox, .production],
      keychain: SystemKeychain(allowsPrompt: false), transport: URLSessionPushTransport()
    ) else {
      printError("push: no APNs key could be loaded; push stays off. Without Hardmax's key, opt in to the Tamok "
        + "push relay with \"pushRelay\": true (docs/PUSH-RELAY.md)")
      return nil
    }
    let names = pushClient.environments.map(\.rawValue).sorted().joined(separator: ", ")
    let done = config.pushDone ? ", done pushes on" : ""
    printError("push: on (\(names)\(done)); alerts carry the agent name, host name and a session hash only")
    return pushClient
  }

  /// `serve`'s APNs client: only with push on and the relay not chosen.
  static func directPushClient(_ config: HostConfig) -> APNsClient? {
    config.pushEnabled && !config.pushRelay ? loadPushClient(config) : nil
  }

  /// `serve`'s relay sender: only with push on and the relay chosen (TAM-147).
  static func relayPushSender(_ config: HostConfig) -> PushRelaySender? {
    config.pushEnabled && config.pushRelay ? loadPushRelay(config) : nil
  }

  /// The push relay sender for `serve` in relay mode (TAM-147), or nil when the install id cannot be stored.
  static func loadPushRelay(_ config: HostConfig) -> PushRelaySender? {
    do {
      let hostID = try PushRelayHostID.load(directory: config.dataDirectory)
      printError("push: on through the Tamok push relay at \(config.pushRelayOrigin); the relay sees a generic "
        + "alert kind, a session hash and the encrypted preview, never the host name or the text")
      return PushRelaySender(origin: config.pushRelayOrigin, hostID: hostID)
    } catch {
      printError("push: the relay install id could not be stored in the data directory; push stays off")
      return nil
    }
  }

  /// Deletes a revoked device's relay registration at the relay (best effort), when it lives on this host's relay.
  static func unregisterAtRelay(_ registration: PushRelayRegistration?, config: HostConfig) async {
    guard let registration, registration.relay == config.pushRelayOrigin,
          let hostID = try? PushRelayHostID.load(directory: config.dataDirectory) else { return }
    let sender = PushRelaySender(origin: config.pushRelayOrigin, hostID: hostID)
    if await sender.unregister(registration) {
      print("Deleted its push relay registration.")
    }
  }
}

extension TamokCommandLine {
  static func parseSubcommand(_ arguments: [String]) throws -> Command {
    switch arguments[0] {
    case "serve":
      try parseServe(arguments.dropFirst())
    case "push-test":
      try parsePushTest(arguments.dropFirst())
    case "sim-preview" where arguments.count == 3:
      .simPreview(title: arguments[1], body: arguments[2])
    case "pair", "serve-route":
      try parsePairing(arguments)
    case "devices":
      try parseDevices(arguments)
    case "local-models", "keep-awake", "hooks", "hook", "integrations":
      try parseIntegration(arguments)
    case "automations":
      try parseAutomations(arguments)
    default:
      throw ParseError.invalid("unknown command \(arguments.joined(separator: " "))")
    }
  }

  static func parseDevices(_ arguments: [String]) throws -> Command {
    switch arguments {
    case ["devices", "list"]: .devicesList
    case let words where words.count == 3 && words[0] == "devices" && words[1] == "revoke":
      .devicesRevoke(words[2])
    default: throw ParseError.invalid("unknown command \(arguments.joined(separator: " "))")
    }
  }

  /// A standalone keeper fixture can exercise the regular pairing API against a disposable Keychain.
  private static func keeperOnlyRuntime(config: HostConfig) throws -> HostRuntime {
    let path = ProcessInfo.processInfo.environment["TAMOK_FIXTURE_PREVIEW_KEYCHAIN"]
    let repository = ProcessInfo.processInfo.environment["TAMOK_KEEPER_ONLY_REPOSITORY"]
    return try HostRuntime(
      config: config, previewKeys: path.map { KeychainPreviewKeys(disposablePath: $0) },
      repos: repository.map { RepoCatalogSource.keeperRepository($0) }
    )
  }

  static func revokeDevice(_ id: String) async throws -> Int32 {
    let config = try HostConfig.load()
    let store = DeviceStore(directory: config.dataDirectory)
    // Relay mode (TAM-147): the registration goes too, so the revoked phone's handle stops working at the relay.
    let registration = await store.list().first { $0.id == id }?.pushRelay
    do {
      guard try await store.revoke(id: id) else {
        printError("No device \(id). See: tamok-host devices list")
        return 1
      }
    } catch DeviceStoreError.previewKeyUnavailable {
      await unregisterAtRelay(registration, config: config)
      printError("Device revoked. Retry after Keychain access is restored to finish deleting its preview key.")
      return 1
    }
    print("Revoked \(id). Its token stops working on the next connect.")
    await unregisterAtRelay(registration, config: config)
    return 0
  }
}
