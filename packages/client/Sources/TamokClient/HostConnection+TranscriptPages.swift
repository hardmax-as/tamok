import Foundation
import TamokProtocol

/// "Load earlier" (TAM-179): asks the host for the page before the oldest entry the store holds. The page frame is
/// applied by the store as it arrives, before its `writeResult`; a request answered without a readable page is
/// reported in the chat. A read: nothing reaches the session.
public extension HostConnection {
  func loadEarlierTranscript(sessionId: String) async throws(ConnectionError) {
    guard await store.sessions[sessionId]?.capabilities.contains(.readTranscriptPages) == true else {
      throw .server(WireError(code: .notSupported, message: "This host cannot load earlier messages."))
    }
    let before = await store.transcript(for: sessionId).first?.id
    guard pageRequests[sessionId] == nil else { return }
    let id = Self.requestId()
    pageRequests[sessionId] = id
    defer { pageRequests[sessionId] = nil }
    await store.loadingEarlier(sessionId)
    do {
      // A wide read of a long transcript can take a few seconds on the host.
      try await write(
        .readTranscriptPage(requestId: id, sessionId: sessionId, before: before), id: id, pending: nil,
        extraTimeout: .seconds(20)
      )
    } catch {
      await store.earlierFailed(sessionId, message: error.message)
      throw error
    }
    guard await store.transcriptBook.wasAnswered(id) else {
      if case let .failed(message) = await store.earlierTranscript(for: sessionId) {
        throw .server(WireError(code: .adapterFailed, message: message))
      }
      let message = "Earlier messages could not be read."
      await store.earlierFailed(sessionId, message: message)
      throw .server(WireError(code: .adapterFailed, message: message))
    }
  }
}
