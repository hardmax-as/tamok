import Foundation
import TamokProtocol

public extension ZmxSource {
  func startTargets(path _: String) async throws -> [StartTarget] {
    guard configuration.supacodePath != nil else { return [] }
    return [StartTarget(id: "supacode", sourceId: id, title: "SupaCode")]
  }

  func start(_ launch: AgentLaunch, targetId: String) async throws -> String {
    try await TerminalStart.requireTarget(targetId, in: startTargets(path: launch.cwd))
    guard let cli = configuration.supacodePath else { throw SourceError.notSupported }
    let prepared = try ShellStartLauncher(launch: launch)
    let tab = UUID().uuidString.lowercased()
    do {
      let listed = try await TerminalStart.run(CommandRequest(
        cli, ["worktree", "list", "--timeout", "3"], maxOutputBytes: 256 * 1024
      ), runner: runner)
      if !listed.split(separator: "\n").contains(where: { String($0).removingPercentEncoding == launch.cwd + "/" }) {
        _ = try await TerminalStart.run(CommandRequest(
          cli, ["repo", "open", launch.cwd, "--timeout", "10"], timeout: .seconds(12), maxOutputBytes: 4096
        ), runner: runner)
      }
      _ = try await TerminalStart.run(CommandRequest(cli, [
        "tab", "new", "--worktree", SupaCodeStart.identifier(launch.cwd), "--id", tab,
        "--input", prepared.command, "--background", "--timeout", "10",
      ], timeout: .seconds(12), maxOutputBytes: 4096), runner: runner)
      return "supa-" + tab
    } catch {
      prepared.cleanup()
      throw error
    }
  }

  func createStartWorktree(repo: RepoEntry, branch: String) async throws -> String {
    guard let cli = configuration.supacodePath else { throw SourceError.notSupported }
    try await StartWorktrees(runner: runner).validate(repo: repo, branch: branch)
    let reply = try await TerminalStart.run(CommandRequest(cli, [
      "repo", "worktree-new", "--repo", SupaCodeStart.identifier(repo.id), "--branch", branch,
      "--no-upstream", "--background", "--timeout", "30",
    ], timeout: .seconds(32), maxOutputBytes: 8192), runner: runner)
    guard let path = reply.removingPercentEncoding, path.hasPrefix("/"), !path.contains("\n") else {
      throw SourceError.commandFailed("SupaCode returned no worktree")
    }
    return path.hasSuffix("/") ? String(path.dropLast()) : path
  }
}
