import Foundation
import TamokProtocol

/// Reading one subagent's transcript (TAM-47). Read-only: no write gate, no audit.
extension SessionRegistry {
  static let unknownSubagent = WireError(code: .unknownSession, message: "No such subagent in this session")

  /// Only subagents the session lists are readable, so a client cannot probe other files through a session.
  public func subagentTranscript(sessionID: String, subagentID: String, limit: Int) async throws -> [TranscriptEntry] {
    guard let session = session(sessionID) else { throw SourceError.unknownSession(sessionID) }
    guard session.subagents?.contains(where: { $0.id == subagentID }) == true else { throw Self.unknownSubagent }
    let route = try route(for: sessionID, needs: .readTranscript)
    do {
      return try await route.source.subagentTranscript(sessionID: route.rawID, subagentID: subagentID, limit: limit)
    } catch SourceError.unknownSession {
      throw Self.unknownSubagent
    }
  }
}
