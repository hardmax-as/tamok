import Foundation
import TamokProtocol

/// The Mac's own tools for onboarding (`HostSettings.machine`): Tailscale, the GitHub CLI and OpenCode. Only reads:
/// it looks for each executable and asks Tailscale's CLI for its state (`tailscale status --json --peers=false`). It
/// never signs in, starts, installs or changes anything, and nothing it reads is logged.
public struct MachineTools: Sendable {
  /// The Mac App Store and standalone Tailscale apps ship their CLI inside the app.
  static let tailscaleApp = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"

  let runner: any CommandRunner
  /// The executable named `name`, or nil (`ExecutableLocator.find` in a real run).
  let locate: @Sendable (String) -> String?

  public init(runner: any CommandRunner, locate: @escaping @Sendable (String) -> String? = MachineTools.find) {
    self.runner = runner
    self.locate = locate
  }

  /// Each tool where the feature that uses it looks, so onboarding never disagrees with it: OpenCode as a start
  /// finds it (the host's PATH too), gh as the pull-request reader does, and Tailscale in the usual directories,
  /// then inside its app.
  @Sendable
  public static func find(_ name: String) -> String? {
    find(name, environment: ProcessInfo.processInfo.environment) { FileManager.default.isExecutableFile(atPath: $0) }
  }

  static func find(_ name: String, environment: [String: String], isExecutable: (String) -> Bool) -> String? {
    switch name {
    case "opencode":
      StartModelCatalog.findExecutable(.opencode, environment: environment)
    case "gh":
      PullRequestProvider.findGh(isExecutable: isExecutable)
    case "tailscale":
      ExecutableLocator.find(name) ?? (isExecutable(tailscaleApp) ? tailscaleApp : nil)
    default:
      nil
    }
  }

  /// `githubLookups` is the host's GitHub setting: nil when the host has no GitHub readers.
  public func detect(githubLookups: Bool?) async -> [DetectedTool] {
    await [tailscale(), githubCLI(lookups: githubLookups), opencode()]
  }

  func tailscale() async -> DetectedTool {
    let id = "tailscale"
    let name = "Tailscale"
    guard let path = locate(id) else {
      return DetectedTool(
        id: id, name: name, kind: .network, state: .notInstalled,
        hint: "Install Tailscale so the phone can reach this Mac away from home."
      )
    }
    let request = CommandRequest(
      path, ["status", "--json", "--peers=false"], timeout: .seconds(3), maxOutputBytes: 256 * 1024
    )
    let result = try? await runner.run(request)
    // Only a complete answer from a successful run counts: a failed run never reads as connected.
    let state = result.flatMap { $0.status == 0 && !$0.truncated ? Self.backendState($0.stdout) : nil }
    switch state {
    case "Running":
      return DetectedTool(id: id, name: name, kind: .network, state: .connected)
    case "NeedsLogin", "NeedsMachineAuth":
      return DetectedTool(
        id: id, name: name, kind: .network, state: .available, hint: "Sign in to Tailscale on this Mac."
      )
    case "Stopped":
      return DetectedTool(
        id: id, name: name, kind: .network, state: .available, hint: "Tailscale is off. Turn it on in the menu bar."
      )
    case "Starting":
      return DetectedTool(id: id, name: name, kind: .network, state: .available, hint: "Tailscale is starting.")
    default:
      return DetectedTool(
        id: id, name: name, kind: .network, state: .available, hint: "Tailscale is installed but does not answer."
      )
    }
  }

  /// `BackendState` from `tailscale status --json`, or nil.
  static func backendState(_ json: Data) -> String? {
    (try? JSONDecoder().decode(TailscaleStatus.self, from: json))?.backendState
  }

  func githubCLI(lookups: Bool?) -> DetectedTool {
    let id = "gh"
    let name = "GitHub CLI"
    guard locate(id) != nil else {
      return DetectedTool(
        id: id, name: name, kind: .developerTool, state: .notInstalled,
        hint: "Install gh to see pull requests and CI on the phone."
      )
    }
    guard lookups != false else {
      return DetectedTool(
        id: id, name: name, kind: .developerTool, state: .off,
        hint: "Turn on GitHub lookups to see pull requests and CI."
      )
    }
    return DetectedTool(id: id, name: name, kind: .developerTool, state: .connected)
  }

  /// OpenCode has no hooks: its sessions are read from the terminals it runs in.
  func opencode() -> DetectedTool {
    guard locate("opencode") != nil else {
      return DetectedTool(
        id: "opencode", name: "OpenCode", kind: .agent, state: .notInstalled,
        hint: "Not found on this Mac. Install OpenCode to start it from the phone."
      )
    }
    return DetectedTool(id: "opencode", name: "OpenCode", kind: .agent, state: .connected)
  }
}

/// The one field of `tailscale status --json` the host reads.
private struct TailscaleStatus: Decodable {
  var backendState: String?
  enum CodingKeys: String, CodingKey {
    case backendState = "BackendState"
  }
}
