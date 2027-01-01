import Foundation
import TamokProtocol

extension SessionRegistry {
  /// Explicitly closes a managed terminal session (such as Tamok Rosta) after user confirmation in a client.
  /// Refuses active (`working` / `needsYou`, or running background work) sessions unless `force` is true.
  func closeSession(sessionID: String, force: Bool) async throws {
    guard let session = merged[sessionID] else { throw SourceError.unknownSession(sessionID) }
    guard session.capabilities.contains(.closeSession) else {
      throw WireError(
        code: .notSupported,
        message: "This terminal cannot be closed from Tamok. Close it on the Mac instead."
      )
    }
    guard let route = routes[sessionID] else { throw SourceError.unknownSession(sessionID) }
    // Background shells outlive the agent's turn; closing the terminal would end them too.
    let isActive = switch session.state {
    case .working, .needsYou: true
    case .idle, .done, .failed, .unknown: session.backgroundWork == true
    }
    if isActive, !force {
      throw WireError(
        code: .refused,
        message: "This session is active. Confirm interrupting it before closing."
      )
    }
    try await route.source.closeSession(sessionID: route.rawID, force: force)
    if parked.removeValue(forKey: sessionID) != nil {
      parkingFile?.save(parked)
    }
    if customTitles.removeValue(forKey: sessionID) != nil {
      titlesFile?.save(customTitles)
    }
    await refresh(sourceID: route.source.id)
  }
}
