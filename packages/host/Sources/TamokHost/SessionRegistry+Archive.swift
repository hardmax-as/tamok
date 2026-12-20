import Foundation
import TamokProtocol

public extension SessionRegistry {
  /// Archives a finished session after a client's tap: parks it until unparked, refused when it works or needs the
  /// user by now. Never ends the terminal. A client cannot close a terminal: no check made before ending it can rule
  /// out a job its shell starts in between, so a finished terminal is closed on the Mac.
  func archive(sessionID: String) async throws {
    guard let session = merged[sessionID] else { throw SourceError.unknownSession(sessionID) }
    switch session.state {
    case .working, .needsYou:
      throw WireError(code: .refused, message: "This session is busy again. It was not archived.")
    case .idle, .done, .failed, .unknown:
      try await park(sessionID: sessionID, until: nil)
    }
  }
}
