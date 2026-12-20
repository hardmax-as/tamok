import TamokProtocol

extension ClientConnection {
  func handleAgentSearch(_ frame: ClientFrame) async {
    let request: String
    switch frame {
    case let .searchAgentSessions(id, _, _), let .deleteAgentSearchIndex(id): request = id
    default: return
    }
    do {
      guard request.utf8.count <= 128 else {
        throw WireError(code: .tooLarge, message: "The search request ID is too long.")
      }
      guard searchV1 else {
        throw WireError(code: .unsupportedVersion, message: "Agent session search requires search version 1.")
      }
      guard searchLimiter.allow("search") else {
        throw WireError(code: .rateLimited, message: "Please wait before searching again.")
      }
      try await requirePairedDevice()
      searchTask?.cancel()
      if case let .searchAgentSessions(_, query, scope) = frame {
        let context = SearchContext(server: server, deviceId: deviceId, outbox: outbox)
        searchTask = Self.spawnAgentSearch(context, request: request, query: query, scope: scope)
      } else {
        let page = try await server.agentSearch.delete()
        try await requirePairedDevice()
        Self.reply(page, request: request, outbox: outbox)
      }
    } catch {
      outbox.yield(.writeResult(requestId: String(request.prefix(128)), error: Self.wireError(error)))
    }
  }

  private struct SearchContext: Sendable {
    let server: HostServer
    let deviceId: String
    let outbox: Outbox
  }

  private static func spawnAgentSearch(
    _ context: SearchContext, request: String, query: String, scope: AgentSearchScope
  ) -> Task<Void, Never> {
    Task {
      do {
        let repos = await context.server.repos?.latest?.catalog.repos ?? []
        let page = try await context.server.agentSearch.search(query, scope: scope, repos: repos)
        try Task.checkCancellation()
        guard await context.server.devices.contains(id: context.deviceId) else { throw SourceError.notSupported }
        Self.reply(page, request: request, outbox: context.outbox)
        if page.stillIndexing == true {
          try? await context.server.agentSearch.finishRefresh()
        }
      } catch {
        context.outbox.yield(.writeResult(requestId: request, error: Self.wireError(error)))
      }
    }
  }

  private static func reply(_ result: AgentSearchPage, request: String, outbox: Outbox) {
    var page = result
    func frame() -> ServerFrame {
      .agentSearch(requestId: request, page: page)
    }
    while !page.results.isEmpty, (encode(frame())?.utf8.count ?? .max) > WireLimits.maxFrameBytes {
      page.results.removeLast()
    }
    outbox.yield(frame())
  }
}
