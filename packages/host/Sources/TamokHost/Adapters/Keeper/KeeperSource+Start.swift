#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

extension KeeperSource {
  static let startTargetID = "rosta"
  static let startTargetTitle = "Tamok Workspace (rosta)"

  func startTargets(path _: String) async throws -> [StartTarget] {
    guard availableShell() != nil else { return [] }
    return [StartTarget(id: Self.startTargetID, sourceId: id, title: Self.startTargetTitle)]
  }

  func start(_ launch: AgentLaunch, targetId: String) async throws -> String {
    try await TerminalStart.requireTarget(targetId, in: startTargets(path: launch.cwd))
    guard let shellStart else { throw KeeperStart.unavailable }
    let launchDir = preferredLaunchDirectory()
    guard let root = directory.openRoot(at: launchDir) else { throw KeeperStart.unavailable }
    defer { close(root) }
    guard flock(root, LOCK_EX | LOCK_NB) == 0, hasLaunchCapacity else { throw KeeperStart.unavailable }
    let name = try shellStart.launchAgent(directoryPath: launchDir, launch: launch)
    try observeStartedShell(name)
    return name
  }

  func createStartWorktree(repo: RepoEntry, branch: String) async throws -> String {
    try await StartWorktrees(runner: ProcessCommandRunner()).create(repo: repo, branch: branch)
  }

  /// Prefer the Tamok Workspace Rosta directory when present and observed by this host so agents started from
  /// iPhone surface automatically as live tabs inside Tamok Workspace, even when running standalone `tamok-host`.
  func preferredLaunchDirectory() -> String {
    let workspaceSuffix = "/\(KeeperSigning.workspaceIdentifier)/Host/rosta"
    let candidates = [directory.path] + directory.extraPaths
    if let workspacePath = candidates.first(where: { $0.hasSuffix(workspaceSuffix) }),
       let fd = directory.openRoot(at: workspacePath)
    {
      close(fd)
      return workspacePath
    }
    return directory.path
  }
}
