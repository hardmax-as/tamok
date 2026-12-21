import Foundation

/// The conversation a message was written for: its agent, the agent's own session and the shell instance, as the user
/// saw them when they tapped Send. Activity, titles and turns are left out on purpose: they change in a session that
/// still takes the message.
///
/// `sendText`, `submitLiveDraft` and `interruptAndSend` carry it when the user left the app since the tap (a slow
/// upload). The host then types nothing once
/// another conversation runs there. An older host ignores the field and only checks for an open prompt, as before.
public struct TextRecipient: Codable, Equatable, Hashable, Sendable {
  public let agent: String
  public let agentSessionID: String?
  public let terminalInstance: UUID?

  public init(agent: String, agentSessionID: String? = nil, terminalInstance: UUID? = nil) {
    self.agent = agent
    self.agentSessionID = agentSessionID
    self.terminalInstance = terminalInstance
  }

  public init(_ session: SessionSummary) {
    self.init(
      agent: session.agent, agentSessionID: session.agentSessionID, terminalInstance: session.terminalInstance
    )
  }

  /// Another agent, conversation or shell runs in the session now. An identity either side does not know proves
  /// nothing.
  public func isReplaced(in session: SessionSummary) -> Bool {
    func differs<T: Equatable>(_ old: T?, _ new: T?) -> Bool {
      if let old, let new {
        old != new
      } else {
        false
      }
    }
    return session.agent != agent || differs(agentSessionID, session.agentSessionID)
      || differs(terminalInstance, session.terminalInstance)
  }

  public static let replaced = WireError(
    code: .refused,
    message: "Another agent or conversation is open in this session now. Check it, then tap Retry.",
    noSessionInput: true
  )
}
