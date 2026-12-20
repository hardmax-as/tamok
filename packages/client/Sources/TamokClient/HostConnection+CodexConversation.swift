import TamokProtocol

public extension HostConnection {
  internal func keepConversationReply(_ frame: ServerFrame) {
    guard case let .codexConversation(id, page) = frame, conversationReads[id]?.request == page.read else { return }
    conversationReads[id]?.reply = page
  }

  func readCodexConversation(_ read: CodexConversationRead) async throws(ConnectionError) -> CodexConversationPage {
    guard await store.sessions[read.sessionId]?.codexConversationScope == read.scope else {
      throw .server(WireError(code: .refused, message: "This conversation selection has expired."))
    }
    let id = Self.requestId()
    conversationReads[id] = (read, nil)
    defer { conversationReads[id] = nil }
    try await write(.readCodexConversation(requestId: id, read: read), id: id, pending: nil)
    guard let page = conversationReads[id]?.reply,
          await store.sessions[read.sessionId]?.codexConversationScope == read.scope
    else { throw .server(WireError(code: .refused, message: "This conversation selection has expired.")) }
    return page
  }
}
