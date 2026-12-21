import Foundation
import TamokClient
import TamokProtocol

struct KeySheetTarget: Hashable, Identifiable {
  let sessionID: String
  let shell: UUID?
  let agentID: String?
  let revision: UUID
  let connection: UUID
  func send(_ input: TerminalSheetInput, using client: any HostClient) async throws(ConnectionError) {
    try await client.sheetInput(input, sessionId: sessionID, revision: revision, liveID: connection)
  }

  var id: Self {
    self
  }
}

extension SessionDetailModel {
  var currentKeyTarget: KeySheetTarget? {
    guard isLive, let connection = store.liveID, let session, showsQuickKeys, requiredUpdate == nil,
          session.acceptsSheetInput, let revision = session.keyboardRevision else { return nil }
    return KeySheetTarget(
      sessionID: session.id,
      shell: session.terminalInstance,
      agentID: session.agentSessionID,
      revision: revision, connection: connection
    )
  }

  func acceptsKeys(to target: KeySheetTarget) -> Bool {
    keySheet == target && currentKeyTarget == target
  }
}
