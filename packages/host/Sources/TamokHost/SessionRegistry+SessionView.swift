import Foundation
import TamokProtocol

/// The session view's writes (TAM-17, TAM-33).
extension SessionRegistry {
  public func paste(text: String, sessionID: String) async throws {
    try await requireUnpromptedInput(sessionID)
    let route = try route(for: sessionID, needs: .sendText)
    try await route.source.paste(text: text, sessionID: route.rawID)
    await refresh(sourceID: route.source.id)
  }

  /// Re-reads the source that owns `sessionID` (interrupt and send polls this while it waits).
  func refreshSource(of sessionID: String) async {
    guard let route = try? route(for: sessionID, needs: []) else { return }
    await refresh(sourceID: route.source.id)
  }
}
