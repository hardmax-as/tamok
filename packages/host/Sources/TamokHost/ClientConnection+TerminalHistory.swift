import TamokProtocol

extension ClientConnection {
  func readTerminalHistory(requestId: String, sessionId: String, before: TerminalHistoryCursor?) async {
    guard requestId.utf8.count <= 128 else {
      outbox.yield(.error(WireError(code: .tooLarge, message: "The history request ID is too long.")))
      return
    }
    do {
      guard historyLimiter.allow("history") else {
        throw WireError(code: .rateLimited, message: "Please wait before reading terminal history again.")
      }
      let route = try await server.registry.route(for: sessionId, needs: .readTerminalHistory)
      guard before?.isValid != false else { throw SourceError.stalePrompt }
      let page = try await route.source.terminalHistory(sessionID: route.rawID, before: before)
      let frame = ServerFrame.terminalHistory(requestId: requestId, sessionId: sessionId, page: page)
      guard page?.isBounded != false, (Self.encode(frame)?.utf8.count ?? .max) <= WireLimits.maxFrameBytes else {
        throw SourceError.commandFailed("Terminal history is too large")
      }
      outbox.yield(frame)
      outbox.yield(.writeResult(requestId: requestId, error: nil))
    } catch {
      outbox.yield(.writeResult(requestId: requestId, error: Self.wireError(error)))
    }
  }
}
