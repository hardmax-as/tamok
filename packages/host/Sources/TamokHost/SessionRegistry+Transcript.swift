import Foundation
import TamokProtocol

public extension SessionRegistry {
  func transcript(sessionID: String, limit: Int) async throws -> [TranscriptEntry] {
    let terminal = try route(for: sessionID, needs: .readTranscript)
    let route = transcriptRoutes[sessionID] ?? terminal
    let cwd = merged[sessionID]?.cwd
    let entries: [TranscriptEntry] = if let orca = terminal.source as? OrcaSource {
      try await orcaTranscript(sessionID, terminal: terminal, history: route, orca: orca, limit: limit)
    } else {
      try await TranscriptImages.$store.withValue(transcriptImages.writer(for: sessionID)) {
        try await route.source.transcript(sessionID: route.rawID, limit: limit)
      }
    }
    // Tool operands use the session's working directory, which may be a subfolder of the Git root.
    guard let cwd, cwd.hasPrefix("/") else { return entries }
    return entries.map { entry in
      guard let paths = entry.toolFilePaths else { return entry }
      var copy = entry
      copy.toolFilePaths = paths.map { path in
        path.hasPrefix("/") || path.hasPrefix("~") ? path : FileAccessPolicy.normalized(cwd + "/" + path)
      }
      return copy
    }
  }
}
