import TamokProtocol

public extension HostConnection {
  func setModel(_ change: ModelChange, sessionId: String) async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(
      .setModel(requestId: id, sessionId: sessionId, change: change), id: id,
      pending: PendingWrite(id: id, sessionId: sessionId, kind: .setModel, startedAt: now()),
      extraTimeout: .seconds(8)
    )
  }

  func scheduleModelSwitch(_ plan: ModelSwitchPlan, sessionId: String) async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(
      .scheduleModelSwitch(requestId: id, sessionId: sessionId, plan: plan), id: id,
      pending: PendingWrite(id: id, sessionId: sessionId, kind: .setModel, startedAt: now())
    )
  }

  func cancelModelSwitch(sessionId: String) async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(
      .cancelModelSwitch(requestId: id, sessionId: sessionId), id: id,
      pending: PendingWrite(id: id, sessionId: sessionId, kind: .setModel, startedAt: now())
    )
  }
}
