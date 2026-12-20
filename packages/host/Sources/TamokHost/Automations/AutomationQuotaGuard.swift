import Foundation
import TamokProtocol

/// Enforces the default 80% weekly quota guard (capped at <= 95%) before any automation launches (`TAM-249`).
public struct AutomationQuotaGuard: Sendable {
  public enum Decision: Equatable, Sendable {
    case allowed(weeklyPercentUsed: Double?)
    case paused(usedPercent: Double, limitPercent: Int, reason: String)

    public var isPaused: Bool {
      if case .paused = self {
        return true
      }
      return false
    }
  }

  private let readLimits: @Sendable () async -> UsageLimits?
  private let now: @Sendable () -> Date

  public init(
    readLimits: @escaping @Sendable () async -> UsageLimits?,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.readLimits = readLimits
    self.now = now
  }

  /// Evaluates whether `rule` may run right now under its weekly quota ceiling.
  public func evaluate(for rule: AutomationRule) async -> Decision {
    let limits = await readLimits()
    let time = now()
    let effectiveLimit = min(
      max(rule.weeklyQuotaPausePercent, AutomationLimits.minWeeklyQuotaPausePercent),
      AutomationLimits.maxWeeklyQuotaPausePercent
    )
    guard let used = Self.weeklyPercentUsed(for: rule.agentKind, from: limits, at: time) else {
      return .allowed(weeklyPercentUsed: nil)
    }
    if used >= Double(effectiveLimit) {
      let rounded = Int(used.rounded())
      let reason = "Paused by quota guard: \(rule.agentKind.rawValue) weekly usage is \(rounded)% "
        + "(limit \(effectiveLimit)%)."
      return .paused(usedPercent: used, limitPercent: effectiveLimit, reason: reason)
    }
    return .allowed(weeklyPercentUsed: used)
  }

  /// Computes host-wide snapshot indicators for UI badges and status responses.
  public func overview(for rules: [AutomationRule]) async -> (paused: Bool, weeklyPercentUsed: Double?) {
    let limits = await readLimits()
    let time = now()
    let enabledRules = rules.filter(\.enabled)
    let pausedAny = enabledRules.contains { rule in
      let limit = min(
        max(rule.weeklyQuotaPausePercent, AutomationLimits.minWeeklyQuotaPausePercent),
        AutomationLimits.maxWeeklyQuotaPausePercent
      )
      guard let used = Self.weeklyPercentUsed(for: rule.agentKind, from: limits, at: time) else {
        return false
      }
      return used >= Double(limit)
    }
    let overallWeekly = Self.weeklyPercentUsed(for: nil, from: limits, at: time)
    if enabledRules.isEmpty, let overallWeekly {
      return (overallWeekly >= Double(AutomationLimits.defaultWeeklyQuotaPausePercent), overallWeekly)
    }
    return (pausedAny, overallWeekly)
  }

  /// Highest active weekly usage percentage for `agent` (or across all agents when `agent` is nil).
  public static func weeklyPercentUsed(
    for agent: StartAgent?,
    from limits: UsageLimits?,
    at now: Date
  ) -> Double? {
    guard let windows = limits?.windows else { return nil }
    let weekly = windows.filter { window in
      let isWeekly = (window.windowMinutes ?? 0) >= 6 * 1440 || window.id.lowercased().contains("weekly")
      guard isWeekly else { return false }
      if let agent {
        return window.agent.lowercased() == agent.rawValue
      }
      return true
    }
    let percents = weekly.compactMap { window -> Double? in
      guard let value = window.observation(at: now).percent, value.isFinite else { return nil }
      return min(max(value, 0), 100)
    }
    return percents.max()
  }
}
