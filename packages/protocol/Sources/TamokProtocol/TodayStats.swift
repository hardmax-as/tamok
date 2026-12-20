import Foundation

// MARK: - Today stats (TAM-49)

/// The day so far on this host, from local session records and observed status transitions. "Today" starts at local
/// midnight on the host, like the earnings windows. Sent after the
/// snapshot, on every change and every minute while an agent works. Added in v1 without a version bump:
/// older apps cannot decode the `todayStats` frame and skip it as an unknown frame (`HostTransport.receive`).
public struct TodayStats: Codable, Equatable, Hashable, Sendable {
  /// Local midnight on the host that starts this day.
  public var dayStart: Date
  /// Seconds since `dayStart` in which at least one session was working: the union of every session's
  /// working intervals, so parallel agents count once.
  public var agentSeconds: Double
  /// Sum of each agent session's working seconds, and the number of contributing sessions.
  public var agentHoursSeconds: Double?
  public var agentCount: Int?
  /// True when bounded backfill or retention may have omitted work, or legacy work lacks session ownership.
  public var isLowerBound: Bool?
  /// Host-local union segments allow clients to union concurrent work on different machines.
  public var activeIntervals: [DateInterval]?
  public var topSessions: [TimeRow]?
  public var repositories: [TimeRow]?
  public var waits: [Wait]?

  public struct TimeRow: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var seconds: Double
    public init(name: String, seconds: Double) {
      self.name = name
      self.seconds = seconds
    }
  }

  public struct Wait: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var since: Date
    public var answerSeconds: Double?
    public var pending: Bool
    public init(name: String, since: Date, answerSeconds: Double?, pending: Bool) {
      self.name = name
      self.since = since
      self.answerSeconds = answerSeconds
      self.pending = pending
    }
  }

  /// Sessions that were working or needed you at some point today.
  public var sessionsActive: Int
  /// Times a session moved into "needs you" today.
  public var neededYou: Int
  /// Completed waits today, including waits carried over midnight. Absent on older hosts.
  public var answerCount: Int?
  /// The median time from "needs you" to the session's next working or idle state, over today's answered
  /// waits. Nil until one is answered.
  public var medianAnswerSeconds: Double?
  /// Sessions working right now. While above 0 the app may count `agentSeconds` up from `asOf`.
  public var workingNow: Int
  /// When the host computed these figures.
  public var asOf: Date

  public init(
    dayStart: Date,
    agentSeconds: Double,
    agentHoursSeconds: Double? = nil,
    agentCount: Int? = nil,
    sessionsActive: Int,
    neededYou: Int,
    answerCount: Int? = nil,
    medianAnswerSeconds: Double?,
    workingNow: Int,
    asOf: Date
  ) {
    self.dayStart = dayStart
    self.agentSeconds = agentSeconds
    self.agentHoursSeconds = agentHoursSeconds
    self.agentCount = agentCount
    self.sessionsActive = sessionsActive
    self.neededYou = neededYou
    self.answerCount = answerCount
    self.medianAnswerSeconds = medianAnswerSeconds
    self.workingNow = workingNow
    self.asOf = asOf
  }
}
