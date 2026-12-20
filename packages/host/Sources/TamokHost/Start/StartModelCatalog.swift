import Foundation
import TamokProtocol

/// Probe CLI flags once when serving starts. Reading a sheet and confirming a launch only inspect local files.
struct StartModelCatalog {
  struct Installation: Equatable {
    let path: String
    let stat: BoundedFile.Stat

    init?(_ executable: String?) {
      guard let executable else { return nil }
      path = URL(fileURLWithPath: executable).resolvingSymlinksInPath().path
      guard let stat = BoundedFile.stat(path) else { return nil }
      self.stat = stat
    }
  }

  private let locate: @Sendable (StartAgent) -> String?
  private var installations: [StartAgent: Installation] = [:]

  init(locate: @escaping @Sendable (StartAgent) -> String? = findExecutable) {
    self.locate = locate
  }

  static func findExecutable(_ agent: StartAgent) -> String? {
    findExecutable(agent, environment: ProcessInfo.processInfo.environment)
  }

  /// OpenCode and Pi are also found on the host's own PATH; the others only in the usual directories.
  static func findExecutable(_ agent: StartAgent, environment: [String: String]) -> String? {
    guard agent == .opencode || agent == .pi else { return ExecutableLocator.find(agent.rawValue) }
    let path = environment["PATH"] ?? ""
    let directories = path.split(separator: ":").filter { $0.hasPrefix("/") }.map(String.init)
    return ExecutableLocator.find(agent.rawValue, in: directories + ExecutableLocator.defaultDirectories())
  }

  func verifiedInstallation(for agent: StartAgent) -> Installation? {
    verifiedInstallation(for: agent, executable: locate(agent))
  }

  private func verifiedInstallation(for agent: StartAgent, executable: String?) -> Installation? {
    guard let known = installations[agent], known == Installation(executable) else { return nil }
    return known
  }

  func launchExecutable(for agent: StartAgent, configured: Bool) throws -> String {
    guard let executable = locate(agent) else {
      throw WireError(code: .notSupported, message: "\(agent.rawValue) is not installed on this host.")
    }
    guard configured || agent == .opencode || agent == .pi else { return executable }
    guard let known = verifiedInstallation(for: agent, executable: executable) else {
      let message = switch agent {
      case .opencode:
        "OpenCode start is unavailable. Restart the host after installing a supported version."
      case .pi:
        "Pi start is unavailable. Restart the host after installing a supported version."
      case .claude, .codex:
        "The agent installation has changed."
      }
      throw WireError(code: .notSupported, message: message)
    }
    return known.path
  }

  mutating func detect() async {
    for agent in StartAgent.allCases {
      guard let binary = Installation(locate(agent)) else { continue }
      let request = CommandRequest(binary.path, ["--help"], timeout: .seconds(3), maxOutputBytes: 64 * 1024)
      if let result = try? await ProcessCommandRunner().run(request), result.status == 0, !result.truncated,
         Self.recognizes(result.stdoutString, for: agent)
      {
        installations[agent] = binary
      }
    }
  }

  static func recognizes(_ help: String, for agent: StartAgent) -> Bool {
    switch agent {
    case .claude:
      help.contains("--model <model>") && help.contains("--effort <level>")
        && help.contains("(low, medium, high, xhigh, max)")
    case .codex:
      help.contains("--model <MODEL>") && help.contains("--config <key=value>")
    case .opencode:
      help.contains("opencode <subcommand> [flags] [<directory>]") && help.split(separator: "\n").contains {
        $0.split(whereSeparator: \.isWhitespace).starts(with: ["--prompt", "string"])
      }
    case .pi:
      help.contains("--session <path|id>") && help.contains("--thinking <level>") && help.contains("--mode <mode>")
    }
  }

  func options(for agent: StartAgent, fixtures: Bool) -> [StartModelOption] {
    guard fixtures || verifiedInstallation(for: agent) != nil else { return [] }
    switch agent {
    case .claude:
      return ModelChange.models(for: "claude").map { name in
        let efforts: [String] = switch name {
        case "opus": ModelChange.efforts(for: "claude")
        case "sonnet": ["low", "medium", "high"]
        default: []
        }
        return StartModelOption(name: name, efforts: efforts)
      }
    case .codex:
      if fixtures {
        return ModelChange.models(for: "codex").map { StartModelOption(name: $0, efforts: ["low", "medium", "high"]) }
      }
      let home = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex")
      let cap = 2 * 1024 * 1024
      guard let data = RecentConversations.readBytes(
              home.appending(path: "models_cache.json"),
              limit: cap + 1,
              tail: false
            ),
            data.count <= cap else { return [] }
      return Self.codexOptions(data)
    case .opencode, .pi:
      return []
    }
  }

  static func codexOptions(_ data: Data) -> [StartModelOption] {
    guard let rows = JSONLines.object(data)?["models"] as? [[String: Any]] else { return [] }
    return ModelChange.models(for: "codex").compactMap { name in
      guard let row = rows.first(where: { $0["slug"] as? String == name && $0["visibility"] as? String == "list" }),
            let levels = row["supported_reasoning_levels"] as? [[String: String]] else { return nil }
      let efforts = levels.compactMap { $0["effort"] }
      return StartModelOption(name: name, efforts: ModelChange.efforts(for: "codex").filter(efforts.contains))
    }
  }
}
