import Foundation

/// Search v1 runs on the paired host. Scope values are absolute catalog paths.
public enum AgentSearchScope: Codable, Equatable, Sendable {
  case all
  case worktree(String)
  case project(String)
}

public struct AgentSearchHit: Codable, Equatable, Sendable {
  public let title: String
  public let snippet: String
  public let agent: StartAgent
  public let folder: String
  public let worktree: String
  public let project: String
  /// True when byte limits excluded part of the source. The count covers indexed messages.
  public let sampled: Bool
  public let messageCount: Int
  /// The client derives age from the timestamp, including after a result has been displayed for a while.
  public let lastActivity: Date
  public let sessionId: UUID
  /// Display or pass to a separate, user-initiated resume flow. Never shell syntax.
  public let resumeCommand: [String]

  public init(
    title: String,
    snippet: String,
    agent: StartAgent,
    folder: String,
    worktree: String,
    project: String,
    messageCount: Int,
    sampled: Bool = false,
    lastActivity: Date,
    sessionId: UUID
  ) {
    self.title = title
    self.snippet = snippet
    self.agent = agent
    self.folder = folder
    self.worktree = worktree
    self.project = project
    self.sampled = sampled
    self.messageCount = messageCount
    self.lastActivity = lastActivity
    self.sessionId = sessionId
    resumeCommand = [agent.rawValue, agent == .claude ? "--resume" : "resume", sessionId.uuidString.lowercased()]
  }
}

public struct AgentSearchPage: Codable, Equatable, Sendable {
  public let enabled: Bool
  public let indexLocation: String
  /// Present while the host is still reconciling its local index.
  public var stillIndexing: Bool?
  public var results: [AgentSearchHit]

  public init(enabled: Bool, indexLocation: String, results: [AgentSearchHit]) {
    self.enabled = enabled
    self.indexLocation = indexLocation
    self.results = results
  }
}
