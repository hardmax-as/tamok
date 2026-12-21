import Foundation
import TamokProtocol

/// Transcript, model and subagent lookups for herdr panes whose native agent session id is reported.
extension HerdrSource {
  func paneActivity(
    _ pane: HerdrPane,
    agent: AgentKind?,
    cwd: String?,
    codexTail: CodexEnricher.RolloutTail?
  ) async -> TailActivity? {
    guard let value = pane.sessionValue else { return codexTail?.activity }
    switch agent {
    case .claude: return await claude?.lastActivity(sessionId: value, cwd: cwd)
    case .gemini: return await gemini?.lastActivity(conversationID: value)
    case .codex, .opencode, .pi, .kimi, nil: return codexTail?.activity
    }
  }

  /// Recorded settings for panes whose agent session id herdr reports.
  func modelInfo(_ pane: HerdrPane, cwd: String?) async -> SessionModel? {
    guard let value = pane.sessionValue else { return nil }
    switch transcriptAgent(pane) {
    case .claude:
      guard let path = await claude?.transcriptPath(sessionId: value, cwd: cwd) else { return nil }
      return await claude?.tailSummary(path: path).model
    case .codex:
      guard let path = await codex?.rolloutPath(threadID: value) else { return nil }
      return await codex?.tailSummary(path: path).model
    case .gemini:
      return await gemini?.observedModel(conversationID: value)
    case .opencode, .pi, .kimi, nil:
      return nil
    }
  }

  func transcriptAgent(_ pane: HerdrPane) -> AgentKind? {
    guard pane.sessionKind == "id", pane.sessionValue != nil else { return nil }
    switch pane.sessionAgent {
    case "claude" where claude != nil: return .claude
    case "codex" where codex != nil: return .codex
    case "gemini", "agy": return gemini == nil ? nil : .gemini
    default: return nil
    }
  }

  public func transcript(sessionID: String, limit: Int) async throws -> [TranscriptEntry] {
    let pane = try await pane(for: sessionID)
    guard let value = pane.sessionValue else { throw SourceError.notSupported }
    switch transcriptAgent(pane) {
    case .claude:
      guard let claude, let path = await claude.transcriptPath(sessionId: value, cwd: pane.foregroundCwd ?? pane.cwd)
      else { return [] }
      return await claude.transcript(path: path, limit: limit)
    case .codex:
      guard let codex, let path = await codex.rolloutPath(threadID: value) else { return [] }
      return await codex.transcript(path: path, limit: limit)
    case .gemini:
      guard let gemini, let path = await gemini.transcriptPath(conversationID: value) else { return [] }
      return await gemini.transcript(path: path, limit: limit)
    case .opencode, .pi, .kimi, nil:
      throw SourceError.notSupported
    }
  }

  /// Subagents of the pane's agent session (TAM-47), when herdr reports its id.
  func subagents(_ pane: HerdrPane, cwd: String?) async -> [SubagentSummary]? {
    guard let value = pane.sessionValue else { return nil }
    switch transcriptAgent(pane) {
    case .claude: return await claude?.subagents(sessionId: value, cwd: cwd)
    case .codex: return await codex?.subagents(threadID: value)
    case .opencode, .gemini, .pi, .kimi, nil: return nil
    }
  }

  public func subagentTranscript(sessionID: String, subagentID: String, limit: Int) async throws -> [TranscriptEntry] {
    let pane = try await pane(for: sessionID)
    guard let value = pane.sessionValue else { throw SourceError.notSupported }
    let entries: [TranscriptEntry]? = switch transcriptAgent(pane) {
    case .claude:
      await claude?.subagentTranscript(
        sessionId: value, cwd: pane.foregroundCwd ?? pane.cwd, agentID: subagentID, limit: limit
      )
    case .codex:
      await codex?.subagentTranscript(parentThreadID: value, threadID: subagentID, limit: limit)
    case .opencode, .gemini, .pi, .kimi, nil:
      throw SourceError.notSupported
    }
    guard let entries else { throw SourceError.unknownSession(subagentID) }
    return entries
  }
}
