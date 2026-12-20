import Foundation
import TamokProtocol

/// `SessionSummary.activeSubagentCount` (ActiveSubagents.swift). The session's state stays what the main agent
/// reports; clients decide how to show an idle session with subagents at work.
extension SessionRegistry {
  /// Notes one hook event's subagent activity. Returns whether the session's count changed; the caller then
  /// republishes once, together with the event's own state signal if it has one.
  public func noteSubagents(_ event: ClaudeHookEvent, at date: Date) -> Bool {
    let before = activeSubagents.count(for: event.sessionID, at: date)
    activeSubagents.apply(event, at: date)
    return activeSubagents.count(for: event.sessionID, at: date) != before
  }

  /// Sets the count on the one row the session's hooks matched in this recompute, so an idle duplicate tab of the
  /// same conversation never borrows it, and only while that row still runs an agent (not a plain shell).
  func decorateActiveSubagents(_ rows: inout [String: SessionSummary], keys: [String: String], at date: Date) {
    activeSubagents.expire(at: date)
    for (id, key) in keys {
      guard let row = rows[id], AgentKind(rawValue: row.agent) != nil else { continue }
      rows[id]?.setActiveSubagents(activeSubagents.count(for: key, at: date))
    }
  }
}
