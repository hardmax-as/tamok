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
}
