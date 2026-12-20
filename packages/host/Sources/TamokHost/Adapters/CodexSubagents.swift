import Foundation
import TamokProtocol

// Codex multi-agent subagents (TAM-47), verified on codex-cli 0.169.0
// (docs/versions/2026-11-28-codex-subagents.md): each subagent is its own rollout whose `session_meta` names
// `parent_thread_id`, written by the parent's process.

public extension CodexParsers {
  /// A subagent's status from its own rollout's turn events.
  static func subagentStatus(_ status: TurnStatus) -> SubagentSummary.Status {
    switch (status.inTurn, status.lastEnd) {
    case (true?, _): .running
    case (false?, "turn_aborted"): .stopped
    case (false?, _): .done
    case (nil, _): .unknown
    }
  }

  /// "Boole · review_parser": the nickname and the task name from `agent_path` ("/root/review_parser").
  static func subagentTitle(nickname: String?, agentPath: String?) -> String {
    let task = agentPath.flatMap { $0.split(separator: "/").last.map(String.init) }
    switch (nickname, task) {
    case let (nickname?, task?): return "\(nickname) · \(task)"
    case let (nickname?, nil): return nickname
    case let (nil, task?): return task
    case (nil, nil): return "Subagent"
    }
  }
}

extension CodexEnricher {
  /// How far back `subagents(threadID:)` looks for subagent rollouts.
  static let subagentLookback: TimeInterval = 24 * 60 * 60

  /// Subagents of `parentID` among already listed rollouts; remembers their paths for `subagentTranscript`.
  func subagents(of parentID: String, among rollouts: [Rollout]) -> [SubagentSummary] {
    rollouts.filter { $0.meta.parentThreadID == parentID }.map { rollout in
      subagentRollouts[rollout.meta.id] = (parentID, rollout.path)
      let tail = tailSummary(path: rollout.path)
      let status = CodexParsers.subagentStatus(tail.status)
      return SubagentSummary(
        id: rollout.meta.id,
        title: CodexParsers.subagentTitle(nickname: rollout.meta.nickname, agentPath: rollout.meta.agentPath),
        status: status,
        activityLine: status == .running ? tail.activity.activityLine : nil,
        startedAt: rollout.meta.startedAt,
        lastActivityAt: tail.activity.lastActivityAt
      ).capped
    }
  }

  /// Subagents of a thread id (herdr panes report the native thread id).
  public func subagents(threadID: String) -> [SubagentSummary] {
    subagents(of: threadID, among: recentRollouts(since: Date().addingTimeInterval(-Self.subagentLookback)))
  }

  /// One subagent's transcript, or nil unless `threadID` is a known subagent of `parentThreadID`.
  public func subagentTranscript(parentThreadID: String, threadID: String, limit: Int) -> [TranscriptEntry]? {
    if subagentRollouts[threadID] == nil {
      _ = subagents(threadID: parentThreadID)
    }
    guard let known = subagentRollouts[threadID], known.parent == parentThreadID else { return nil }
    return transcript(path: known.path, limit: limit)
  }
}
