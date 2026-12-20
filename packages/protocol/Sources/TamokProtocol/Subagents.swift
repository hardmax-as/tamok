import Foundation

// MARK: - Subagents (TAM-47)

/// A helper agent that a session's agent started inside the same session: a Claude Code Agent-tool run
/// (foreground or background) or a Codex multi-agent thread. Sent in `SessionSummary.subagents`, which is
/// nil from hosts that predate it and when a session has none, so old and new apps and hosts keep decoding
/// each other. Every text is untrusted session data, capped by the host and again by the app.
public struct SubagentSummary: Codable, Equatable, Hashable, Identifiable, Sendable {
  public enum Status: String, Codable, Equatable, Hashable, Sendable {
    case running
    case done
    case failed
    /// Stopped by the user or interrupted before it finished.
    case stopped
    /// The host cannot tell (no end recorded and no activity for a long time), or a status this app version
    /// does not know. Decoding never fails on a new value.
    case unknown

    public init(from decoder: any Decoder) throws {
      let raw = try decoder.singleValueContainer().decode(String.self)
      self = Status(rawValue: raw) ?? .unknown
    }
  }

  /// The agent's own id: Claude's `agentId` ("a" + 16 hex), Codex's thread id. Unique within its session.
  public var id: String
  /// What it was asked to do: the Agent tool's description, or Codex's nickname and task name. Capped at
  /// `WireLimits.maxPreviewCharacters`.
  public var title: String
  /// "general-purpose", "Explore", a custom agent's name, or Codex's role. Nil when unknown.
  public var agentType: String?
  public var status: Status
  /// The subagent's last tool call or answer, capped at `WireLimits.maxActivityCharacters`. Nil when it is not
  /// running.
  public var activityLine: String?
  public var startedAt: Date?
  /// The timestamp of its last real message (never the file's mtime).
  public var lastActivityAt: Date?

  public init(
    id: String,
    title: String,
    agentType: String? = nil,
    status: Status,
    activityLine: String? = nil,
    startedAt: Date? = nil,
    lastActivityAt: Date? = nil
  ) {
    self.id = id
    self.title = title
    self.agentType = agentType
    self.status = status
    self.activityLine = activityLine
    self.startedAt = startedAt
    self.lastActivityAt = lastActivityAt
  }

  /// A copy with every text capped to the wire limits.
  public var capped: SubagentSummary {
    var copy = self
    copy.id = String(id.prefix(WireLimits.maxSubagentIDCharacters))
    copy.title = WireLimits.truncate(title, to: WireLimits.maxPreviewCharacters)
    copy.agentType = agentType.map { WireLimits.truncate($0, to: 64) }
    copy.activityLine = activityLine.map { WireLimits.truncate($0, to: WireLimits.maxActivityCharacters) }
    return copy
  }

  /// Running first, then the most recently active (start time when nothing else is known), then by id.
  public static func ordered(_ list: [SubagentSummary]) -> [SubagentSummary] {
    list.sorted { lhs, rhs in
      let (left, right) = (lhs.status == .running, rhs.status == .running)
      if left != right {
        return left
      }
      let leftTime = lhs.lastActivityAt ?? lhs.startedAt ?? .distantPast
      let rightTime = rhs.lastActivityAt ?? rhs.startedAt ?? .distantPast
      if leftTime != rightTime {
        return leftTime > rightTime
      }
      return lhs.id < rhs.id
    }
  }
}

public extension WireLimits {
  /// At most this many subagents per session on the wire: every running one first, then the most recent.
  static let maxSubagents = 12
  static let maxSubagentIDCharacters = 64
  /// `SessionSummary.activeSubagentCount` never goes above this.
  static let maxActiveSubagents = 99
}

public extension SessionSummary {
  /// Subagents that are running now, for the inbox row's "N running" badge.
  var runningSubagentCount: Int {
    subagents?.count { $0.status == .running } ?? 0
  }

  /// True while the host reports subagents at work in this session, whatever the main agent's state. Unlike
  /// `runningSubagentCount`, read from transcripts (a killed run can look running for an hour), the count comes
  /// from the agent's hooks and drops a subagent that has been silent for 30 minutes.
  var hasActiveSubagents: Bool {
    (activeSubagentCount ?? 0) > 0
  }

  /// Sets `activeSubagentCount`, capped at `WireLimits.maxActiveSubagents`; nil when there are none.
  mutating func setActiveSubagents(_ count: Int) {
    activeSubagentCount = count > 0 ? min(count, WireLimits.maxActiveSubagents) : nil
  }

  /// Returns a copy with `subagents` ordered, capped to `WireLimits.maxSubagents` and their texts capped;
  /// nil when the list is empty.
  func withSubagents(_ list: [SubagentSummary]?) -> SessionSummary {
    var copy = self
    let ordered = SubagentSummary.ordered(list ?? []).prefix(WireLimits.maxSubagents).map(\.capped)
    copy.subagents = ordered.isEmpty ? nil : Array(ordered)
    return copy
  }
}

/// One subagent's transcript, read-only: the answer to `ClientFrame.readSubagent`. The host sends it, then
/// `writeResult` with the same `requestId` (nil error); on failure only the `writeResult` with the error.
public struct SubagentTranscript: Codable, Equatable, Sendable {
  public var sessionId: String
  public var subagentId: String
  public var entries: [TranscriptEntry]

  public init(sessionId: String, subagentId: String, entries: [TranscriptEntry]) {
    self.sessionId = sessionId
    self.subagentId = subagentId
    self.entries = entries
  }
}
