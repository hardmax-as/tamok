import Foundation
import TamokProtocol
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// What the settings service looks at in a real `serve` run and in fixture mode (TAM-50).
public extension SourceRegistration {
  /// The launchd label `scripts/install-host` and docs/OPERATIONS.md use. launchd sets `XPC_SERVICE_NAME` to
  /// the job's label (seen on the installed host, 2026-11-28; docs/versions/2026-11-28-launchd-xpc-service-name.md).
  static let launchdLabel = "com.hardmax.tamok-host"

  /// True when this process is either the standalone LaunchAgent (`com.hardmax.tamok-host`) or the bundled
  /// Workspace `SMAppService` agent (`<workspaceBundleId>.host-agent`), whose KeepAlive restarts it after exit.
  static func runsUnderLaunchd(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    executable: URL? = nil
  ) -> Bool {
    guard let service = environment["XPC_SERVICE_NAME"], !service.isEmpty else { return false }
    if service == launchdLabel {
      return true
    }
    let resolvedExecutable = executable ?? (try? HookSocket.ownExecutable()).map { URL(fileURLWithPath: $0) }
    if let resolvedExecutable,
       let workspaceID = BundledHelper.workspaceIdentifier(executable: resolvedExecutable.resolvingSymlinksInPath())
    {
      return service == "\(workspaceID).host-agent"
    }
    return false
  }

  /// The settings environment for `serve`. Fixture mode never touches the real home: its hooks go into a
  /// throwaway home in the data directory, and its tools are invented.
  static func settingsEnvironment(
    config: HostConfig,
    fixtures: Bool,
    restart: (@Sendable () async -> Void)?
  ) throws -> HostSettingsService.Environment {
    let executable = try HookSocket.ownExecutable()
    if fixtures {
      var environment = HostSettingsService.Environment(
        home: fixtureHome(dataDirectory: config.dataDirectory),
        executablePath: executable,
        terminals: fixtureTerminals,
        njunisReachable: { true },
        restart: restart
      )
      environment.machine = { _ in fixtureMachine }
      let dataDirectory = config.dataDirectory
      environment.njunisInstaller = NjunisInstaller.fixture(
        enableIntegration: {
          try HostSettingsFile.write(
            [SettingChange(key: HostSettingKey.njunisEnabled, value: .bool(true))],
            directory: dataDirectory
          )
        },
        isIntegrationEnabled: {
          (try? HostSettingsFile.read(directory: dataDirectory))?.njunis?.enabled == true
        }
      )
      return environment
    }
    let probes = probes(for: config)
    let njunis = config.njunis?.location() ?? NjunisLocation.resolve()
    var environment = HostSettingsService.Environment(
      home: FileManager.default.homeDirectoryForCurrentUser,
      executablePath: executable,
      terminals: { active in await terminalTools(probes: probes, active: active) },
      njunisReachable: { await daemonAnswers(njunis.baseURL) },
      restart: restart,
      githubCLI: PullRequestProvider.findGh() != nil
    )
    let apns = config.apns
    environment.apnsKeysPresent = { apns.keysPresent() }
    let machine = MachineTools(runner: ProcessCommandRunner())
    environment.machine = { lookups in await machine.detect(githubLookups: lookups) }
    environment.njunisInstaller = NjunisInstaller.live(dataDirectory: config.dataDirectory, location: njunis)
    return environment
  }

  /// One row per source that runs (connected), needs a setting first (its reason as the hint), or is
  /// installed but not running (a start hint). Tools that are not installed are left out: the list is about
  /// this Mac. The checks only read, as the detector's do.
  static func terminalTools(probes: [SourceProbe], active: [String]) async -> [DetectedTool] {
    var tools: [DetectedTool] = []
    for probe in probes {
      let name = probe.name ?? probe.id
      if active.contains(probe.id) {
        tools.append(DetectedTool(id: probe.id, name: name, kind: .terminal, state: .connected))
        continue
      }
      if case let .needsSetup(reason) = await probe.check() {
        tools.append(DetectedTool(id: probe.id, name: name, kind: .terminal, state: .needsOptIn, hint: reason))
      } else if probe.isInstalled?() == true {
        tools.append(DetectedTool(id: probe.id, name: name, kind: .terminal, state: .available, hint: probe.hint))
      }
    }
    return tools
  }

  /// Whether anything answers HTTP on the Njunis daemon's loopback port. No token is read or sent: a 401 is
  /// an answer. One second at most.
  static func daemonAnswers(_ baseURL: URL) async -> Bool {
    var request = URLRequest(url: baseURL.appending(path: "status"), timeoutInterval: 1)
    request.httpMethod = "GET"
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    guard let (_, response) = try? await session.data(for: request) else { return false }
    return response is HTTPURLResponse
  }

  // MARK: Fixture mode

  /// `<data dir>/fixture-home` with a Claude Code settings file that already holds another tool's hook (so
  /// an install shows it is kept) and an empty `.codex`. Created once.
  static func fixtureHome(dataDirectory: URL) -> URL {
    let home = dataDirectory.appending(path: "fixture-home", directoryHint: .isDirectory)
    let claude = home.appending(path: ".claude")
    let settings = claude.appending(path: "settings.json")
    try? FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: home.appending(path: ".codex"), withIntermediateDirectories: true)
    if !FileManager.default.fileExists(atPath: settings.path) {
      let json = #"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say done"}]}]}}"#
      FileManager.default.createFile(atPath: settings.path, contents: Data((json + "\n").utf8))
    }
    return home
  }

  /// Invented machine tools: Tailscale connected, gh installed with lookups off, OpenCode missing.
  static let fixtureMachine = [
    DetectedTool(id: "tailscale", name: "Tailscale", kind: .network, state: .connected),
    DetectedTool(
      id: "gh", name: "GitHub CLI", kind: .developerTool, state: .off,
      hint: "Turn on GitHub lookups to see pull requests and CI."
    ),
    DetectedTool(
      id: "opencode", name: "OpenCode", kind: .agent, state: .notInstalled,
      hint: "Not found on this Mac. Install OpenCode to start it from the phone."
    ),
  ]

  /// The fixture sources as connected, plus an installed tmux and a kitty that needs remote control.
  @Sendable
  static func fixtureTerminals(active: [String]) -> [DetectedTool] {
    active.map { id in
      let name = id == "fixture-herdr" ? "herdr (fixture)" : "zmx (fixture)"
      return DetectedTool(id: id, name: name, kind: .terminal, state: .connected)
    } + [
      DetectedTool(
        id: "tmux", name: "tmux", kind: .terminal, state: .available, hint: "Start tmux and Tamok picks it up."
      ),
      DetectedTool(
        id: "kitty", name: "kitty", kind: .terminal, state: .needsOptIn,
        hint: "Turn on allow_remote_control in kitty.conf."
      ),
    ]
  }
}
