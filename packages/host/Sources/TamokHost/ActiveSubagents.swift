import Foundation

/// Subagents at work in each agent session, from hooks alone: `SubagentStart` and `SubagentStop`, the subagent's own
/// events (they carry its `agent_id`), and the running background subagents a main-agent `Stop` lists. The main
/// agent can end its turn while background subagents still run, so this is kept apart from the session's state.
///
/// Bounded in time and size: a subagent silent for `silenceLimit` no longer counts, so a lost `SubagentStop` cannot
/// keep a session busy for ever; `SessionEnd` clears the session, and so does a new prompt from agents whose
/// `UserPromptSubmit` reaches the host (Codex; Claude Code's stays in the terminal, and its `Stop` list resets
/// the count instead).
struct ActiveSubagents {
  /// A subagent's tool calls refresh it; one long command can stay silent for a while.
  static let silenceLimit: TimeInterval = 30 * 60
  static let maxPerSession = 64
  static let maxSessions = 256

  /// Last sign of life of each running subagent, by agent session id.
  private var running: [String: [String: Date]] = [:]
  /// Subagents that stopped, by agent session id, so a hook that arrives out of order never revives one.
  private var stopped: [String: [String: Date]] = [:]

  var isEmpty: Bool {
    running.isEmpty && stopped.isEmpty
  }

  mutating func apply(_ event: ClaudeHookEvent, at date: Date) {
    let key = event.sessionID
    switch event.kind {
    case .sessionEnd where event.root:
      running[key] = nil
      stopped[key] = nil
    case .userPromptSubmit where event.root:
      // A new turn. A background subagent still at work shows itself again with its next event, and the turn's
      // `Stop` lists it.
      running[key] = nil
    case .stop where event.root:
      guard let snapshot = event.runningBackgroundSubagents else { return }
      let ended = stopped[key] ?? [:]
      let next = Dictionary(uniqueKeysWithValues: snapshot.filter { ended[$0] == nil }.map { ($0, date) })
      running[key] = next.isEmpty ? nil : next
      trimSessions()
    case .subagentStop, .stopFailure, .sessionEnd:
      // A subagent's own failure or end stops it as `SubagentStop` does; the main agent's never gets here.
      guard let id = event.agentID else { return }
      running[key]?[id] = nil
      if running[key]?.isEmpty == true {
        running[key] = nil
      }
      Self.note(id, at: date, in: &stopped[key, default: [:]])
      trimSessions()
    default:
      // `SubagentStart`, or any event from inside a subagent.
      guard let id = event.agentID, stopped[key]?[id] == nil else { return }
      Self.note(id, at: date, in: &running[key, default: [:]])
      trimSessions()
    }
  }

  /// Subagents of `key` with a sign of life within `silenceLimit` of `date`.
  func count(for key: String, at date: Date) -> Int {
    running[key]?.values.count { date.timeIntervalSince($0) < Self.silenceLimit } ?? 0
  }

  /// Forgets everything silent for `silenceLimit`.
  mutating func expire(at date: Date) {
    guard !isEmpty else { return }
    func fresh(_ table: [String: [String: Date]]) -> [String: [String: Date]] {
      table.compactMapValues { entries in
        let kept = entries.filter { date.timeIntervalSince($0.value) < Self.silenceLimit }
        return kept.isEmpty ? nil : kept
      }
    }
    running = fresh(running)
    stopped = fresh(stopped)
  }

  private static func note(_ id: String, at date: Date, in entries: inout [String: Date]) {
    if entries[id] == nil, entries.count >= maxPerSession,
       let oldest = entries.min(by: { $0.value < $1.value })?.key
    {
      entries[oldest] = nil
    }
    entries[id] = date
  }

  /// Keeps the `maxSessions` most recently active sessions of each table.
  private mutating func trimSessions() {
    running = Self.trimmed(running)
    stopped = Self.trimmed(stopped)
  }

  private static func trimmed(_ table: [String: [String: Date]]) -> [String: [String: Date]] {
    guard table.count > maxSessions else { return table }
    let newest = table.sorted { ($0.value.values.max() ?? .distantPast) > ($1.value.values.max() ?? .distantPast) }
    return Dictionary(uniqueKeysWithValues: newest.prefix(maxSessions).map { ($0.key, $0.value) })
  }
}
