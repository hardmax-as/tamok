import TamokProtocol

public extension HostConnection {
  internal struct SearchRead { var page: AgentSearchPage? }

  internal func keepSearchReply(_ frame: ServerFrame) {
    guard case let .agentSearch(id, page) = frame, searchReads[id] != nil else { return }
    searchReads[id]?.page = page
    resolve(id, .success(()))
  }

  func searchSessions(_ query: String, scope: AgentSearchScope) async throws(ConnectionError) -> AgentSearchPage {
    let id = Self.requestId()
    return try await searchPage(.searchAgentSessions(requestId: id, query: query, scope: scope), id: id)
  }

  func deleteSearchIndex() async throws(ConnectionError) -> AgentSearchPage {
    let id = Self.requestId()
    return try await searchPage(.deleteAgentSearchIndex(requestId: id), id: id)
  }

  private func searchPage(_ frame: ClientFrame, id: String) async throws(ConnectionError) -> AgentSearchPage {
    searchReads[id] = SearchRead()
    defer { searchReads[id] = nil }
    try await write(frame, id: id, pending: nil, extraTimeout: .seconds(20))
    guard let reply = searchReads[id]?.page else {
      throw .server(WireError(code: .notSupported, message: "Update the host to search past sessions."))
    }
    return reply
  }
}
