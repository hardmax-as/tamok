import Foundation
import TamokProtocol

public extension FixtureSource {
  func startTargets(path _: String) async throws -> [StartTarget] {
    [StartTarget(id: id, sourceId: id, title: "Fixture terminal")]
  }

  func start(_ launch: AgentLaunch, targetId: String) async throws -> String {
    guard targetId == id else { throw SourceError.notSupported }
    let sessionId = "started-" + UUID().uuidString.lowercased()
    add(SessionSummary(
      id: sessionId, title: "New \(launch.agent.rawValue) session", agent: launch.agent.rawValue,
      agentSessionID: launch.conversationId ?? sessionId, source: id, cwd: launch.cwd,
      state: .idle, statusSource: .hook, updatedAt: Date(),
      capabilities: Self.allCapabilities
    ))
    return sessionId
  }

  func createStartWorktree(repo: RepoEntry, branch: String) async throws -> String {
    guard !branch.isEmpty, branch != "main", branch != "master", !branch.contains("..") else {
      throw WireError(code: .refused, message: "Choose a new branch name.")
    }
    return repo.id + "-worktrees/" + branch.replacingOccurrences(of: "/", with: "-")
  }
}
