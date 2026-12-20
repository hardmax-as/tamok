import Foundation

/// A paired client's read against one host-issued scope. A nil thread requests the picker.
public struct CodexConversationRead: Codable, Equatable, Hashable, Sendable {
  public var sessionId: String
  public var scope: UUID
  public var thread: UUID?

  public init(sessionId: String, scope: UUID, thread: UUID? = nil) {
    self.sessionId = sessionId
    self.scope = scope
    self.thread = thread
  }
}

public struct CodexConversationPage: Codable, Equatable, Sendable {
  public struct Choice: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var title: String
    public var updatedAt: Date

    public init(id: UUID, title: String, updatedAt: Date) {
      self.id = id
      self.title = title
      self.updatedAt = updatedAt
    }
  }

  public var read: CodexConversationRead
  public var choices: [Choice]
  public var entries: [TranscriptEntry]

  public init(read: CodexConversationRead, choices: [Choice], entries: [TranscriptEntry]) {
    self.read = read
    self.choices = choices
    self.entries = entries
  }
}
