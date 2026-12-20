import Foundation
import Observation
import TamokClient
import TamokProtocol

/// Which subagent the session view opened (TAM-47).
struct SubagentRoute: Hashable, Identifiable {
  let sessionId: String
  let subagentId: String

  var id: String {
    sessionId + "/" + subagentId
  }
}

/// One subagent's transcript, read-only (TAM-47). Asks the host once on appear and again every few seconds
/// while the subagent runs; never writes anything.
@Observable
final class SubagentTranscriptModel {
  static let refreshInterval: Duration = .seconds(3)

  let sessionId: String
  let subagentId: String
  let store: HostStore
  private let client: (any HostClient)?
  private(set) var errorMessage: String?
  private(set) var requestFinished = false
  var follow = FollowBottom()

  init(sessionId: String, subagentId: String, store: HostStore, client: (any HostClient)?) {
    self.sessionId = sessionId
    self.subagentId = subagentId
    self.store = store
    self.client = client
  }

  var subagent: SubagentSummary? {
    store.sessions[sessionId]?.subagents?.first { $0.id == subagentId }
  }

  var entries: [TranscriptEntry] {
    store.subagentTranscript(sessionId: sessionId, subagentId: subagentId) ?? []
  }

  /// True until the host has answered, or the request failed.
  var isLoading: Bool {
    store.subagentTranscript(sessionId: sessionId, subagentId: subagentId) == nil && !requestFinished
  }

  /// Re-read every few seconds only while the subagent runs and the host is reachable.
  var refreshes: Bool {
    subagent?.status == .running && store.connection.isLive
  }

  func load() async {
    guard let client else {
      errorMessage = ConnectionError.notConnected.message
      requestFinished = true
      return
    }
    do {
      try await client.readSubagent(sessionId: sessionId, subagentId: subagentId)
      errorMessage = nil
    } catch {
      errorMessage = Self.describe(error)
    }
    requestFinished = true
  }

  /// Loads, then keeps the transcript fresh while the subagent runs; ends when the view's task is cancelled.
  func keepFresh() async {
    await load()
    while !Task.isCancelled {
      try? await Task.sleep(for: Self.refreshInterval)
      guard !Task.isCancelled else { return }
      if refreshes {
        await load()
      }
    }
  }

  static func describe(_ error: ConnectionError) -> String {
    switch error {
    case let .server(wire) where wire.code == .notSupported:
      "This host can't show subagent transcripts yet. Update tamok-host on the Mac."
    case let .server(wire) where wire.code == .unknownSession:
      "This subagent is no longer listed by the host."
    default:
      error.message
    }
  }
}
