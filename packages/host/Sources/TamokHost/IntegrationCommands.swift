import Foundation
import TamokProtocol

/// `tamok-host hooks …`, `hook claude|codex …` and `integrations …`: the commands that touch other tools'
/// setup (agent hooks) or optional integrations (njunis). Split from CommandLine.swift.
extension TamokCommandLine {
  static func parseIntegration(_ arguments: [String]) throws -> Command {
    switch (arguments[0], arguments.count) {
    case ("local-models", 1): return .localModels
    case ("keep-awake", 2) where arguments[1] == "status" || KeepAwakeMode(rawValue: arguments[1]) != nil:
      return .keepAwake(KeepAwakeMode(rawValue: arguments[1]))
    case ("hooks", 2) where ["status", "install", "uninstall"].contains(arguments[1]):
      return .hooks(arguments[1])
    case ("integrations", 3 ... 4) where arguments[1] == "njunis":
      guard let action = NjunisAction(rawValue: arguments[2]) else {
        throw ParseError.invalid(
          "use: tamok-host integrations njunis enable|disable|status|install|open-setup [--json]"
        )
      }
      if arguments.count == 4 {
        guard arguments[3] == "--json", [.status, .install, .openSetup].contains(action) else {
          throw ParseError.invalid("use: tamok-host integrations njunis \(action.rawValue) [--json]")
        }
        return .njunis(action, json: true)
      }
      return .njunis(action, json: false)
    case ("hook", 2...) where ["codex", "claude"].contains(arguments[1]):
      return .hook(arguments[1], Array(arguments.dropFirst(2)))
    default:
      throw ParseError.invalid("unknown command \(arguments.joined(separator: " "))")
    }
  }

  /// Installs, removes or reports Tamok's hooks in `~/.claude/settings.json` and `~/.codex/hooks.json`.
  /// Additive and reversible: other tools' hooks stay as they are, and every write keeps a backup.
  static func hooks(_ action: String) throws {
    let config = try HostConfig.load()
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let executable = try HookSocket.ownExecutable()
    let socket = HookSocket.address(directory: config.dataDirectory).path
    let claude = ClaudeHookInstaller(
      settingsPath: home + "/.claude/settings.json",
      executablePath: executable,
      socketPath: socket
    )
    let codex = CodexHookInstaller(
      hooksPath: home + "/.codex/hooks.json",
      executablePath: executable,
      socketPath: socket
    )
    switch action {
    case "install":
      try print("Claude Code: \(claude.install())")
      try print("Codex:       \(codex.install())")
    case "uninstall":
      try print("Claude Code: \(claude.uninstall())")
      try print("Codex:       \(codex.uninstall())")
    default:
      print("Claude Code hooks installed for: \((try? claude.installedEvents())?.joined(separator: ", ") ?? "none")")
      print("Codex hooks installed for:       \((try? codex.installedEvents())?.joined(separator: ", ") ?? "none")")
    }
  }

  static func runNjunis(_ action: NjunisAction, json: Bool = false) async throws -> Int32 {
    let dataDirectory = try HostConfig.defaultDataDirectory()
    switch action {
    case .enable:
      try setNjunis(enabled: true)
      print("njunis earnings card: on. Restart tamok-host to apply.")
      return 0
    case .disable:
      try setNjunis(enabled: false)
      print("njunis earnings card: off. Restart tamok-host to apply.")
      return 0
    case .status:
      if json {
        let installer = NjunisInstaller.live(dataDirectory: dataDirectory)
        let progress = await installer.currentStatus()
        try writeNjunisProgressLine(progress)
        return 0
      }
      let config = try HostConfig.load()
      print("njunis earnings card: \(config.njunis == nil ? "off" : "on")")
      return 0
    case .install:
      let installer = NjunisInstaller.live(dataDirectory: dataDirectory)
      _ = await installer.startInstall { progress in
        if json {
          try? writeNjunisProgressLine(progress)
        } else {
          print("\(progress.phase.rawValue): \(progress.message ?? "")")
        }
      }
      await installer.waitForCompletion()
      let final = await installer.currentStatus()
      return [.connected, .awaitingSetup].contains(final.phase) ? 0 : 1
    case .openSetup:
      let installer = NjunisInstaller.live(dataDirectory: dataDirectory)
      let progress = await installer.openSetup()
      if json {
        try writeNjunisProgressLine(progress)
      } else {
        print("\(progress.phase.rawValue): \(progress.message ?? "")")
      }
      return progress.phase == .failed ? 1 : 0
    }
  }

  private static func writeNjunisProgressLine(_ progress: NjunisInstallProgress) throws {
    var data = try WireCoding.wireEncoder().encode(progress)
    data.append(0x0A)
    try FileHandle.standardOutput.write(contentsOf: data)
  }

  /// Sets `njunis.enabled` in config.json, keeping every other key as it is.
  public static func setNjunis(
    enabled: Bool,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) throws {
    try HostSettingsFile.write(
      [SettingChange(key: HostSettingKey.njunisEnabled, value: .bool(enabled))],
      directory: HostConfig.defaultDataDirectory(environment: environment)
    )
  }

  /// Gets or updates `keepAwakeMode` (`TAM-243`), applying live to a running host when reachable.
  static func runKeepAwake(
    _ mode: KeepAwakeMode?,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) async throws {
    let directory = try HostConfig.defaultDataDirectory(environment: environment)
    guard let mode else {
      let config = try HostConfig.load(environment: environment)
      print(config.keepAwakeMode.rawValue)
      return
    }
    var client = TamokCLI.Client(directory: directory)
    client.timeout = 3
    if await (try? client.post("/cli/keep-awake", KeepAwakeCommandRequest(mode: mode), as: KeepAwakeMode.self)) == nil {
      try HostSettingsFile.write(
        [SettingChange(key: HostSettingKey.keepAwakeMode, value: .string(mode.rawValue))],
        directory: directory
      )
    }
    print(mode.rawValue)
  }

  /// Parses an explicit opt-in SSH local port-forward tunnel (`TAM-254`).
  public static func parseSSHTunnel(_ arguments: [String]) throws -> SSHTunnelCommand {
    try SSHTunnelRunner.parse(arguments)
  }

  /// Validates and prints (`--print`) or runs an explicit opt-in SSH tunnel (`TAM-254`).
  public static func runSSHTunnel(
    _ arguments: [String],
    output: (String) -> Void = { print($0) }
  ) async throws -> Int32 {
    let command = try parseSSHTunnel(arguments)
    return try await SSHTunnelRunner.run(command, output: output)
  }
}

struct KeepAwakeCommandRequest: Codable, Sendable {
  var mode: KeepAwakeMode
}
