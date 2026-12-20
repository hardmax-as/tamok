import Foundation

/// Agents whose interactive start arguments the host supports (TAM-26, TAM-27).
public enum StartAgent: String, Codable, CaseIterable, Equatable, Sendable {
  case claude
  case codex
  case opencode
  case pi

  /// OpenCode's inline string value also accepts a brief beginning with a flag.
  public func briefArguments(_ brief: String) -> [String] {
    guard !brief.isEmpty else { return [] }
    return self == .opencode ? ["--prompt=" + brief] : ["--", brief]
  }
}

/// An existing catalog folder, or a new branch beside its existing worktrees. Paths are revalidated by the host.
public struct StartPlace: Codable, Equatable, Sendable {
  public var repoId: String
  public var path: String
  public var newBranch: String?

  public init(repoId: String, path: String, newBranch: String? = nil) {
    self.repoId = repoId
    self.path = path
    self.newBranch = newBranch
  }
}

public struct StartSessionRequest: Codable, Equatable, Sendable {
  public var sourceId: String
  public var targetId: String
  public var place: StartPlace
  public var agent: StartAgent
  public var brief: String

  public init(sourceId: String, targetId: String, place: StartPlace, agent: StartAgent, brief: String) {
    self.sourceId = sourceId
    self.targetId = targetId
    self.place = place
    self.agent = agent
    self.brief = brief
  }
}

public struct ResumeSessionRequest: Codable, Equatable, Sendable {
  public var start: StartSessionRequest
  /// An agent conversation UUID from `StartOptions.conversations`, never a path or command.
  public var conversationId: String

  public init(start: StartSessionRequest, conversationId: String) {
    self.start = start
    self.conversationId = conversationId
  }
}

/// A paired client approves this exact revision of a saved program on the host.
public struct KeeperResumeOffer: Codable, Equatable, Hashable, Sendable {
  public var revision: String
  public var command: String

  public init(revision: String, command: String) {
    self.revision = revision
    self.command = command
  }
}

/// A running terminal instance. IDs are opaque to the app and checked against current adapter discovery.
public struct StartTarget: Codable, Equatable, Hashable, Identifiable, Sendable {
  public var id: String
  public var sourceId: String
  public var title: String

  public init(id: String, sourceId: String, title: String) {
    self.id = id
    self.sourceId = sourceId
    self.title = title
  }
}

public struct RecentConversation: Codable, Equatable, Identifiable, Sendable {
  public var id: String
  public var agent: StartAgent
  public var title: String
  public var updatedAt: Date

  public init(id: String, agent: StartAgent, title: String, updatedAt: Date) {
    self.id = id
    self.agent = agent
    self.title = title
    self.updatedAt = updatedAt
  }
}

/// A read-only answer for one catalog folder. Conversation contents never travel in this frame.
public struct StartOptions: Codable, Equatable, Sendable {
  public var requestId: String
  public var repoId: String
  public var path: String
  public var targets: [StartTarget]
  public var conversations: [RecentConversation]
  /// Present only when the configured keeper and system shell can be launched by this host.
  public var managedShell: String?
  /// Only an explicit true enables fresh OpenCode starts. Older hosts omit this field.
  public var supportsOpenCode: Bool?
  /// Only an explicit true enables Pi starts and resumes. Older hosts omit this field.
  public var supportsPi: Bool?
  /// Absent on older hosts. The keys are agent identifiers and the values are available model/effort pairs.
  public var launchModels: [String: [StartModelOption]]?
  /// The permission modes this host accepts per agent (`StartPermission`); nil from older hosts, which would
  /// ignore one, so the app then offers none.
  public var permissionModes: [String: [StartPermission]]?

  public init(
    requestId: String,
    repoId: String,
    path: String,
    targets: [StartTarget],
    conversations: [RecentConversation],
    launchModels: [String: [StartModelOption]]? = nil,
    supportsOpenCode: Bool? = nil,
    supportsPi: Bool? = nil
  ) {
    self.requestId = requestId
    self.repoId = repoId
    self.path = path
    self.targets = targets
    self.conversations = conversations
    self.launchModels = launchModels
    self.supportsOpenCode = supportsOpenCode
    self.supportsPi = supportsPi
  }
}

/// Sent before the matching `writeResult`, and replayed for duplicate requests without starting again.
public struct StartSessionResult: Codable, Equatable, Sendable {
  public var requestId: String
  public var sessionId: String?
  public var cwd: String?
  public var error: WireError?

  public init(requestId: String, sessionId: String? = nil, cwd: String? = nil, error: WireError? = nil) {
    self.requestId = requestId
    self.sessionId = sessionId
    self.cwd = cwd
    self.error = error
  }
}

public extension WireLimits {
  static let maxStartBriefBytes = 16 * 1024
  static let maxRecentConversations = 30
  static let maxStartTargets = 32
}
