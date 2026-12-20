import Foundation

// MARK: - Usage limits (TAM-45)

/// The agents' plan usage limits as the host can read them without touching the user's setup
/// (docs/STACK.md "Usage limits"). Sent after the snapshot and whenever a value changes. Added in v1
/// without a version bump: older apps cannot decode the `usageLimits` frame and skip it as unknown.
public struct UsageLimits: Codable, Equatable, Hashable, Sendable {
  /// One entry per agent and window, in display order (Claude first, then Codex, then Gemini; per agent
  /// the order of the source).
  public var windows: [UsageWindow]
  /// When the host read the sources.
  public var asOf: Date

  public init(windows: [UsageWindow], asOf: Date) {
    self.windows = windows
    self.asOf = asOf
  }
}

/// One limit window of one agent: "Claude · weekly · Fable: 7 %, resets in 4 d 20 h".
public struct UsageWindow: Codable, Equatable, Hashable, Identifiable, Sendable {
  /// Stable per agent and window, for example `claude:weekly_all`, `codex:codex:primary`, or `gemini:5h`.
  public var id: String
  /// "claude", "codex", or "gemini" (the same names as `SessionSummary.agent`).
  public var agent: String
  /// The window's length in minutes: 300 for the 5-hour window, 10080 for the weekly one. Nil when the
  /// source does not say.
  public var windowMinutes: Int?
  /// The model a per-model window applies to ("Fable"); nil for the all-models window.
  public var model: String?
  /// 0…100. Nil means unknown: the source is missing, too old, or the window has reset since it was read.
  public var percentUsed: Double?
  /// An older Claude measurement within its known period. Older phones ignore this optional field.
  public var lastKnownPercent: Double?
  /// When the window resets. Nil when unknown.
  public var resetsAt: Date?
  /// The plan the source names ("pro"), when it names one.
  public var plan: String?
  /// When the source captured this value (Claude's `fetchedAtMs`, the Codex event's timestamp).
  public var capturedAt: Date?
  /// Recent observations from this host today, at most one per 15-minute bucket.
  public var history: [Sample]?
  public struct Sample: Codable, Equatable, Hashable, Sendable {
    public var at: Date
    public var percent: Double
    public init(at: Date, percent: Double) {
      self.at = at
      self.percent = percent
    }
  }

  public init(
    id: String,
    agent: String,
    windowMinutes: Int?,
    model: String? = nil,
    percentUsed: Double?,
    resetsAt: Date?,
    plan: String? = nil,
    capturedAt: Date? = nil
  ) {
    self.id = id
    self.agent = agent
    self.windowMinutes = windowMinutes
    self.model = model
    self.percentUsed = percentUsed
    self.resetsAt = resetsAt
    self.plan = plan
    self.capturedAt = capturedAt
  }
}

public extension UsageWindow {
  enum Observation: Equatable, Sendable {
    case current(Double)
    case lastKnown(Double, observedAt: Date)
    case reset
    case unknown

    public var percent: Double? {
      switch self {
      case let .current(value), let .lastKnown(value, _): value
      case .unknown, .reset: nil
      }
    }
  }

  static var claudeFreshInterval: TimeInterval {
    3600
  }

  /// Evaluate at display or alert time so a cached frame also ages and expires while disconnected.
  func observation(at now: Date) -> Observation {
    if let resetsAt, resetsAt <= now {
      return .reset
    }
    if let capturedAt,
       lastKnownPercent != nil || (agent == "claude" && now.timeIntervalSince(capturedAt) >= Self.claudeFreshInterval)
    {
      guard let percent = lastKnownPercent ?? percentUsed, resetsAt != nil else { return .unknown }
      return .lastKnown(percent, observedAt: capturedAt)
    }
    return percentUsed.map(Observation.current) ?? .unknown
  }

  /// Njunis identifies a Codex or Gemini window by pool and duration. Native readers use canonical slot or
  /// window ids (`primary`/`secondary`, `5h`/`weekly`). Neither API identifies the account.
  func matchesAccountWindow(_ other: UsageWindow, now: Date) -> Bool {
    guard matchesWindowIdentity(other) else { return false }
    let sameOpenPeriod: Bool = if let reset = resetsAt, let otherReset = other.resetsAt, reset > now, otherReset > now {
      abs(reset.timeIntervalSince(otherReset)) <= 5 * 60
    } else {
      false
    }
    // An older aggregate needs a matching open period to identify the account on another source.
    if case .lastKnown = observation(at: now) {
      return sameOpenPeriod
    }
    if case .lastKnown = other.observation(at: now) {
      return sameOpenPeriod
    }
    guard let reset = resetsAt, let otherReset = other.resetsAt else { return true }
    return reset <= now || otherReset <= now || sameOpenPeriod
  }

  private func matchesWindowIdentity(_ other: UsageWindow) -> Bool {
    guard agent == other.agent, windowMinutes == other.windowMinutes,
          plan == other.plan || plan == nil || other.plan == nil else { return false }
    if agent == "codex", windowMinutes != nil {
      guard model == other.model || model == nil || other.model == nil else { return false }
      return id.split(separator: ":").dropLast() == other.id.split(separator: ":").dropLast()
    }
    if agent == "gemini", windowMinutes != nil {
      return model == other.model || model == nil || other.model == nil
    }
    return id == other.id && model == other.model
  }
}
