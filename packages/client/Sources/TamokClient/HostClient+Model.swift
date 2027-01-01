import TamokProtocol

/// Model and effort switches, each from an explicit tap on the sheet. "Switch when this turn ends": the host keeps a
/// `ModelSwitchPlan` and types it once the same agent and conversation are idle (`.scheduleModelSwitch`).
public extension HostClient {
  func setModel(_: ModelChange, sessionId _: String) async throws(ConnectionError) {
    throw .notConnected
  }

  func scheduleModelSwitch(_: ModelSwitchPlan, sessionId _: String) async throws(ConnectionError) {
    throw .notConnected
  }

  func cancelModelSwitch(sessionId _: String) async throws(ConnectionError) {
    throw .notConnected
  }
}

public extension ConnectionHostClient {
  func setModel(_ change: ModelChange, sessionId: String) async throws(ConnectionError) {
    try await connection.setModel(change, sessionId: sessionId)
  }

  func scheduleModelSwitch(_ plan: ModelSwitchPlan, sessionId: String) async throws(ConnectionError) {
    try await connection.scheduleModelSwitch(plan, sessionId: sessionId)
  }

  /// Drops a kept switch, or clears how it ended.
  func cancelModelSwitch(sessionId: String) async throws(ConnectionError) {
    try await connection.cancelModelSwitch(sessionId: sessionId)
  }
}
