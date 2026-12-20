import Foundation
import TamokProtocol

/// Validation of an untrusted `todayStats` frame (TAM-49): finite, non-negative, plausible values only.
public nonisolated enum TodayStatsSanitizer {
  static let maxCount = 100_000

  public static func sanitized(_ stats: TodayStats) -> TodayStats? {
    guard stats.agentSeconds.isFinite, stats.agentSeconds >= 0, stats.agentSeconds <= 86400 * 2,
          (0 ... maxCount).contains(stats.sessionsActive), (0 ... maxCount).contains(stats.neededYou),
          (0 ... maxCount).contains(stats.workingNow)
    else { return nil }
    if let median = stats.medianAnswerSeconds, !median.isFinite || median < 0 || median > 86400 * 7 {
      // Nil means no answered waits, not an unavailable or malformed measurement.
      return nil
    }
    var copy = stats
    if let answers = copy.answerCount, !(0 ... maxCount).contains(answers) {
      copy.answerCount = nil
    }
    if let total = copy.agentHoursSeconds, !(0 ... 172_800 * Double(maxCount)).contains(total) {
      copy.agentHoursSeconds = nil
    }
    if let count = copy.agentCount, !(0 ... maxCount).contains(count) {
      copy.agentCount = nil
    }
    func rows(_ input: [TodayStats.TimeRow]?, limit: Int) -> [TodayStats.TimeRow]? {
      input?.prefix(limit).compactMap { row in
        guard (0 ... 172_800 * Double(maxCount)).contains(row.seconds) else { return nil }
        return .init(name: WireLimits.truncate(row.name, to: 80), seconds: row.seconds)
      }
    }
    copy.topSessions = rows(stats.topSessions, limit: 8)
    copy.repositories = rows(stats.repositories, limit: 256)
    copy.waits = stats.waits?.prefix(256).map {
      .init(
        name: WireLimits.truncate($0.name, to: 80),
        since: $0.since,
        answerSeconds: $0.answerSeconds.flatMap { (0 ... 86400 * 365).contains($0) ? $0 : nil },
        pending: $0.pending
      )
    }
    if let spans = stats.activeIntervals, spans.count > 1024 || spans.contains(where: {
      $0.start < stats.dayStart || $0.end > stats.asOf.addingTimeInterval(1) || !(0 ... 172_800).contains($0.duration)
    }) {
      copy.activeIntervals = nil
    }
    return copy
  }

  /// Agent time now: the host's figure, counted up from when it arrived while an agent works, capped at a
  /// day so a stalled connection cannot run away.
  public static func agentSeconds(_ stats: TodayStats, receivedAt: Date, now: Date) -> Double {
    guard stats.workingNow > 0 else { return stats.agentSeconds }
    return min(stats.agentSeconds + max(0, now.timeIntervalSince(receivedAt)), 86400)
  }
}

/// Validation of an untrusted `usageLimits` frame (TAM-45): capped list, capped strings, percent in 0…100
/// (anything else becomes unknown).
public nonisolated enum UsageLimitsSanitizer {
  static let maxWindows = 40
  static let maxText = 40

  public static func sanitized(_ limits: UsageLimits) -> UsageLimits {
    var copy = limits
    copy.windows = limits.windows.prefix(maxWindows).map { window in
      var window = window
      window.id = String(window.id.prefix(200))
      window.agent = String(window.agent.prefix(maxText))
      window.model = window.model.map { WireLimits.truncate($0, to: maxText) }
      window.plan = window.plan.map { WireLimits.truncate($0, to: maxText) }
      if let percent = window.percentUsed, !percent.isFinite || percent < 0 || percent > 100 {
        window.percentUsed = nil
      }
      if let percent = window.lastKnownPercent, !(0 ... 100).contains(percent) || window.percentUsed != nil {
        window.lastKnownPercent = nil
      }
      window.history = window.history.map { Array($0.suffix(100).filter { (0 ... 100).contains($0.percent) }) }
      if let minutes = window.windowMinutes, minutes <= 0 {
        window.windowMinutes = nil
      }
      return window
    }
    return copy
  }
}

// MARK: - Demo

extension DemoScript {
  /// The demo host's day: about four hours of agent time, two agents working now.
  static func todayStats(at now: Date) -> TodayStats {
    var stats = TodayStats(
      dayStart: Calendar.current.startOfDay(for: now),
      agentSeconds: 4 * 3600 + 12 * 60,
      agentHoursSeconds: 25200, agentCount: 4, sessionsActive: 6,
      neededYou: 9,
      medianAnswerSeconds: 100,
      workingNow: 2,
      asOf: now
    )
    stats.answerCount = 9
    stats.topSessions = [
      .init(name: "Parser", seconds: 12000),
      .init(name: "Docs", seconds: 7200),
      .init(name: "Checkout", seconds: 4200),
      .init(name: "Tests", seconds: 1800),
    ]
    stats.repositories = [.init(name: "webshop", seconds: 21000), .init(name: "docs", seconds: 4200)]
    stats.waits = (0 ..< 9).map {
      .init(
        name: $0.isMultiple(of: 2) ? "Parser" : "Docs",
        since: now.addingTimeInterval(-Double($0 + 1) * 600),
        answerSeconds: 100,
        pending: false
      )
    }
    return fitDemoWorkToDay(stats)
  }

  /// Early in the morning the demo has less wall time available for its example turns.
  static func fitDemoWorkToDay(_ input: TodayStats) -> TodayStats {
    var stats = input
    let span = min(stats.agentSeconds, max(0, stats.asOf.timeIntervalSince(stats.dayStart)))
    let scale = stats.agentSeconds > 0 ? span / stats.agentSeconds : 0
    func scaled(_ rows: [TodayStats.TimeRow]?) -> [TodayStats.TimeRow]? {
      rows?.map { .init(name: $0.name, seconds: $0.seconds * scale) }
    }
    stats.topSessions = scaled(stats.topSessions)
    stats.repositories = scaled(stats.repositories)
    stats.agentHoursSeconds = stats.agentHoursSeconds.map { $0 * scale }
    stats.agentSeconds = span
    stats.activeIntervals = [DateInterval(start: stats.asOf.addingTimeInterval(-span), end: stats.asOf)]
    return stats
  }

  /// Invented limits: Claude weekly and per model, an unknown 5-hour window, Codex weekly.
  static func usageLimits(at now: Date) -> UsageLimits {
    let week = now.addingTimeInterval(4 * 86400 + 20 * 3600)
    var limits = UsageLimits(
      windows: [
        UsageWindow(id: "claude:weekly_all", agent: "claude", windowMinutes: 10080, percentUsed: 37, resetsAt: week),
        UsageWindow(
          id: "claude:weekly_scoped:Fable", agent: "claude", windowMinutes: 10080, model: "Fable",
          percentUsed: 7, resetsAt: week
        ),
        UsageWindow(id: "claude:session", agent: "claude", windowMinutes: 300, percentUsed: nil, resetsAt: nil),
        UsageWindow(
          id: "codex:codex:primary", agent: "codex", windowMinutes: 10080, percentUsed: 84,
          resetsAt: now.addingTimeInterval(2 * 86400 + 3 * 3600), plan: "pro"
        ),
      ],
      asOf: now
    )
    let start = Calendar.current.startOfDay(for: now)
    limits.windows[0].history = [0.1, 0.4, 0.6, 1.0].map { fraction in
      .init(at: start.addingTimeInterval(now.timeIntervalSince(start) * fraction), percent: 19 + 18 * fraction)
    }
    return limits
  }
}
