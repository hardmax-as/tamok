import Foundation
import TamokProtocol

/// One subagent's transcript for a zmx session's agent (TAM-47), read-only.
public extension ZmxSource {
  func subagentTranscript(sessionID: String, subagentID: String, limit: Int) async throws -> [TranscriptEntry] {
    guard let enrichment = try await record(for: sessionID).enrichment else { throw SourceError.notSupported }
    return try await enrichment.subagentTranscript(subagentID, limit: limit, claude: claude, codex: codex)
  }
}
