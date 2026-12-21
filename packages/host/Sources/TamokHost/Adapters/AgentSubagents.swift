import Foundation
import TamokProtocol

/// Reading one subagent's transcript for any terminal source whose sessions carry an `AgentEnrichment`
/// (zmx, tmux, plain terminals; TAM-47). The subagents list itself rides on the enrichment.
extension AgentEnrichment {
  /// Throws `notSupported` when the agent has no transcript or no subagent support, `unknownSession` when
  /// `subagentID` is not one of this agent's subagents.
  func subagentTranscript(
    _ subagentID: String,
    limit: Int,
    claude: ClaudeCodeEnricher?,
    codex: CodexEnricher?
  ) async throws -> [TranscriptEntry] {
    guard let path = transcriptPath else { throw SourceError.notSupported }
    let entries: [TranscriptEntry]? = switch agent {
    case .claude:
      await claude?.subagentTranscript(transcriptPath: path, agentID: subagentID, limit: limit)
    case .codex:
      if let parent = agentSessionID {
        await codex?.subagentTranscript(parentThreadID: parent, threadID: subagentID, limit: limit)
      } else {
        nil
      }
    case .opencode, .gemini, .pi, .kimi:
      throw SourceError.notSupported
    }
    guard let entries else { throw SourceError.unknownSession(subagentID) }
    return entries
  }
}
