import Foundation
import TamokProtocol

/// Host-only launch arguments. No permissions, sandbox or agent-home override is added.
///
/// The brief is never part of the arguments: process arguments are visible to other processes for as long
/// as the agent runs. `StartService` delivers it through the source's private text input once the new
/// session is ready (`StartService.deliverBrief`).
public struct AgentLaunch: Sendable {
  public var cwd: String
  public var agent: StartAgent
  public var brief: String
  public var conversationId: String?
  let settings: StartSettings
  var executable = "/usr/bin/env"
  var arguments: [String]

  public init(
    cwd: String,
    agent: StartAgent,
    brief: String,
    conversationId: String? = nil,
    settings: StartSettings = StartSettings(),
    options: [StartModelOption] = []
  ) throws {
    guard brief.utf8.count <= WireLimits.maxStartBriefBytes else {
      throw WireError(code: .tooLarge, message: "The brief can be at most 16 KB.")
    }
    guard !brief.contains("\0"), cwd.hasPrefix("/"), !cwd.contains("\0"),
          cwd.count <= WireLimits.maxPathCharacters
    else {
      throw WireError(code: .refused, message: "The brief or folder is invalid.")
    }
    if let conversationId {
      let valid = agent == .opencode
        ? OpenCodeRecords.validID(conversationId, prefix: "ses")
        : UUID(uuidString: conversationId) != nil
      guard valid else {
        throw WireError(code: .refused, message: "Choose a conversation listed for this folder.")
      }
    }
    self.cwd = cwd
    self.agent = agent
    self.brief = brief
    self.conversationId = conversationId
    guard settings.supported(for: agent, by: options), conversationId == nil || settings == StartSettings() else {
      throw WireError(code: .notSupported, message: "Choose model and effort settings supported for this new session.")
    }
    self.settings = settings
    arguments = [agent.rawValue] + settings.arguments(for: agent)
    if let conversationId {
      switch agent {
      case .claude: arguments += ["--resume", conversationId]
      case .codex: arguments += ["resume", conversationId]
      case .pi, .opencode: arguments += ["--session", conversationId]
      }
    }
  }

  var argv: [String] {
    [executable] + arguments
  }
}

/// Shell-only spawn APIs receive a generated launcher path. User text stays in private argument files,
/// read as data, removed before exec. The sentinel preserves trailing newlines in every argument.
struct ShellStartLauncher {
  let directory: URL

  init(launch: AgentLaunch, directory parent: URL = FileManager.default.temporaryDirectory) throws {
    directory = parent.appending(path: "tamok-start-" + UUID().uuidString.lowercased())
    try FileManager.default.createDirectory(
      at: directory,
      withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700]
    )
    do {
      try write(launch.cwd, name: "cwd")
      for (index, argument) in launch.argv.enumerated() {
        try write(argument, name: "arg-\(index)")
      }
      try write(Self.script, name: "launch.sh")
    } catch {
      cleanup()
      throw error
    }
  }

  var command: String {
    " /bin/sh '" + directory.appending(path: "launch.sh").path.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  func cleanup() {
    try? FileManager.default.removeItem(at: directory)
  }

  private func write(_ value: String, name: String) throws {
    let path = directory.appending(path: name).path
    guard FileManager.default.createFile(
      atPath: path,
      contents: Data(value.utf8),
      attributes: [.posixPermissions: 0o600]
    ) else {
      throw SourceError.commandFailed("Could not prepare the launch arguments")
    }
  }

  private static let script = #"""
  #!/bin/sh
  set -eu
  launch_dir=${0%/*}
  trap '/bin/rm -rf -- "$launch_dir"' EXIT
  launch_cwd=$(/bin/cat "$launch_dir/cwd"; printf x)
  launch_cwd=${launch_cwd%x}
  set --
  launch_index=0
  while [ -f "$launch_dir/arg-$launch_index" ]; do
    launch_arg=$(/bin/cat "$launch_dir/arg-$launch_index"; printf x)
    launch_arg=${launch_arg%x}
    set -- "$@" "$launch_arg"
    launch_index=$((launch_index + 1))
  done
  cd -- "$launch_cwd"
  /bin/rm -rf -- "$launch_dir"
  trap - EXIT
  exec "$@"
  """#
}
