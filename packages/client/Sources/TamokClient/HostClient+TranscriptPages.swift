import Foundation
import TamokProtocol

/// "Load earlier messages" (TAM-179). Fakes and older clients offer nothing.
public extension HostClient {
  func loadEarlierTranscript(sessionId _: String) async throws(ConnectionError) {
    throw .server(WireError(code: .notSupported, message: "This host cannot load earlier messages."))
  }
}

public extension ConnectionHostClient {
  func subscribe(sessionId: String) async {
    await connection.subscribe(sessionId: sessionId)
  }

  func unsubscribe(sessionId: String) async {
    await connection.unsubscribe(sessionId: sessionId)
  }

  func loadEarlierTranscript(sessionId: String) async throws(ConnectionError) {
    try await connection.loadEarlierTranscript(sessionId: sessionId)
  }
}
