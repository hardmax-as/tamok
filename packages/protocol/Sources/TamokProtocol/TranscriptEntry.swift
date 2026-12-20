import Foundation

public struct TranscriptEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
  public enum Role: String, Codable, Equatable, Hashable, Sendable {
    case user
    case assistant
    case tool
    case system
  }

  /// What an entry is beyond its role, when that changes how the app shows it. Nil for ordinary messages.
  public enum Kind: String, Codable, Equatable, Hashable, Sendable {
    /// The agent's summary after compacting the conversation (role `.system`); shown collapsed,
    /// never as a user message.
    case compactionSummary
    /// A message the user sent while the agent was working (role `.user`) that still waits in its queue (TAM-184).
    case queued
    /// A message from another agent session (role `.system`).
    case peerMessage
  }

  public var id: String
  public var role: Role
  public var text: String
  /// Exact file operands parsed from a file tool call. Never inferred from prose or output.
  public var toolFilePaths: [String]?
  public var fileSizes: [String: Int]?
  public var fileRefusals: [String: FilePreviewRefusal]?
  public var toolResult: ToolResult?
  /// Session-scoped previews of photos embedded in a user's message.
  public var userImageIDs: [String]?
  public var toolName: String?
  /// Message time, or the completion time for an answer with a recorded turn end.
  public var timestamp: Date?
  /// The agent's reported working time, in milliseconds, on the last answer of a completed turn.
  public var turnDurationMs: Int?
  public var kind: Kind?

  public init(
    id: String,
    role: Role,
    text: String,
    toolName: String? = nil,
    timestamp: Date? = nil,
    turnDurationMs: Int? = nil,
    kind: Kind? = nil
  ) {
    self.id = id
    self.role = role
    self.text = text
    self.toolName = toolName
    self.timestamp = timestamp
    self.turnDurationMs = turnDurationMs
    self.kind = kind
  }
}
