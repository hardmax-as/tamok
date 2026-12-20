import TamokProtocol

public extension HostConnection {
  internal func keepHistoryReply(_ frame: ServerFrame) {
    guard case let .terminalHistory(id, _, page) = frame, id == historyRequest, page?.isBounded != false else { return }
    historyReply = frame
  }

  func readTerminalHistory(
    sessionId: String,
    before: TerminalHistoryCursor? = nil
  ) async throws(ConnectionError) -> TerminalHistory? {
    guard await store.sessions[sessionId]?.capabilities.contains(.readTerminalHistory) == true else {
      throw .server(WireError(code: .notSupported, message: "History unavailable"))
    }
    guard historyRequest == nil else {
      throw .server(WireError(code: .rateLimited, message: "A history read is in progress"))
    }
    let id = Self.requestId()
    historyRequest = id
    defer {
      historyRequest = nil
      historyReply = nil
    }
    // The bounded zmx path can take five two-second commands including a smaller window and identity check.
    try await write(
      .readTerminalHistory(requestId: id, sessionId: sessionId, before: before),
      id: id,
      pending: nil,
      extraTimeout: .seconds(5)
    )
    guard case let .terminalHistory(_, returnedSession, page)? = historyReply, returnedSession == sessionId else {
      throw .server(WireError(code: .adapterFailed, message: "Missing terminal history reply"))
    }
    guard let page else { return nil }
    let sanitized = TerminalHistory(text: VTSanitizer.plainText(page.text), columns: page.columns, older: page.older)
    guard sanitized.isBounded else {
      throw .server(WireError(code: .adapterFailed, message: "Invalid terminal history"))
    }
    return sanitized
  }
}
