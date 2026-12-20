import Foundation

public enum InboxGroupTint: String, Codable, Equatable, Sendable {
  case slate, stone, sand
}

public struct InboxGroupDefinition: Codable, Equatable, Identifiable, Sendable {
  public var id: UUID
  public var name: String
  public var tint: InboxGroupTint?

  public init(id: UUID, name: String, tint: InboxGroupTint? = nil) {
    self.id = id
    self.name = name
    self.tint = tint
  }
}

public enum InboxGroupMember: Codable, Equatable, Sendable {
  case folder(repoId: String)
  case pinnedSession(sessionId: String)
}

/// Host-local inbox layout. The array is in display order. Collapse and pin preferences belong to each client.
public struct InboxGroups: Codable, Equatable, Sendable {
  public static let wireVersion = 1
  public static let maxGroups = 64
  public static let maxNameCharacters = 80
  public static let maxMembers = 512

  public var groups: [InboxGroupDefinition]
  public var folders: [String: UUID]
  public var pinnedSessions: [String: UUID]

  public init(
    groups: [InboxGroupDefinition] = [],
    folders: [String: UUID] = [:],
    pinnedSessions: [String: UUID] = [:]
  ) {
    self.groups = groups
    self.folders = folders
    self.pinnedSessions = pinnedSessions
  }

  /// The folder assignment applies to future sessions too. A locally pinned row may override it.
  public func groupID(for session: SessionSummary, isPinned: Bool) -> UUID? {
    if isPinned, let group = pinnedSessions[session.id] {
      return group
    }
    return (session.repoRoot ?? session.cwd).flatMap { folders[$0] }
  }
}
