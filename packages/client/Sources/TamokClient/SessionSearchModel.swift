import Foundation
import Observation
import TamokProtocol

@Observable
public final class SessionSearchModel {
  public private(set) var page: AgentSearchPage?
  public private(set) var message: String?
  public private(set) var loading = false
  private var revision = UUID()
  private var pending: Task<Void, Never>?
  let delay: Duration

  public init(delay: Duration = .milliseconds(350)) {
    self.delay = delay
  }

  func resultsNotice(for query: String) -> String? {
    guard let page, page.enabled else { return nil }
    if page.stillIndexing == true {
      return "Still indexing. Search results are incomplete."
    }
    return !query.isEmpty && page.results.isEmpty ? "No matching conversations" : nil
  }

  public func cancel() {
    pending?.cancel()
    revision = UUID()
    page = nil
    message = nil
    loading = false
  }

  public func search(
    _ query: String,
    scope: AgentSearchScope,
    read: @escaping (String, AgentSearchScope) async throws -> AgentSearchPage
  ) {
    cancel()
    guard query.utf8.count <= 256 else {
      message = "Use a shorter search."
      return
    }
    let token = revision
    loading = true
    pending = Task {
      do {
        if !query.isEmpty {
          try await Task.sleep(for: delay)
        }
        let reply = try await read(query, scope)
        guard revision == token else { return }
        var bounded = reply
        bounded.results = reply.enabled ? Array(reply.results.prefix(24)) : []
        page = bounded
      } catch {
        guard revision == token else { return }
        if let failure = error as? ConnectionError, case let .server(wire) = failure, wire.code == .notSupported {
          message = "Session search is unavailable on this host."
        } else {
          message = (error as? ConnectionError)?.message ?? "Search unavailable."
        }
      }
      loading = false
    }
  }
}

/// The machine stays attached to its own catalog, results and start requests.
public struct SessionSearchHost: Identifiable {
  public let id: String
  public let name: String
  public let connection: HostConnection
  public let store: HostStore

  public init(id: String, name: String, connection: HostConnection, store: HostStore) {
    self.id = id
    self.name = name
    self.connection = connection
    self.store = store
  }

  func liveSession(_ hit: AgentSearchHit) -> String? {
    guard store.connection.isLive else { return nil }
    return store.sessions.values.first {
      $0.keeperResume == nil && AgentIdentity(session: $0).mark.rawValue == hit.agent.rawValue &&
        UUID(uuidString: $0.agentSessionID ?? "") == hit.sessionId
    }?.id
  }

  func approvedRepo(_ folder: String) -> RepoEntry? {
    store.repoCatalog?.repos.first { $0.id == folder || $0.worktrees?.contains { $0.path == folder } == true }
  }
}
