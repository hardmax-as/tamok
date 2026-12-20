import SwiftUI
import TamokProtocol

/// Formatting shared by the inbox usage strip and its detail sheet.
nonisolated enum LimitsFormat {
  static let unknown = "unknown"

  /// "Claude · weekly", "Codex · 5-hour", "Gemini · 5-hour".
  static func title(_ window: UsageWindow) -> String {
    "\(agentName(window.agent)) · \(windowName(window.windowMinutes))"
  }

  /// The model a per-model window applies to, else the plan ("pro"), else nil.
  static func detail(_ window: UsageWindow) -> String? {
    window.model ?? window.plan.map { "\($0) plan" }
  }

  /// "37 %"; "unknown" when the host does not know.
  static func percent(_ window: UsageWindow, now: Date) -> String {
    switch window.observation(at: now) {
    case let .current(percent), let .lastKnown(percent, _): "\(Int(percent.rounded())) %"
    case .reset: "reset"
    case .unknown: unknown
    }
  }

  static func observationAge(_ window: UsageWindow, now: Date) -> String? {
    guard case let .lastKnown(_, observedAt) = window.observation(at: now) else { return nil }
    let formatter = DateComponentsFormatter()
    formatter.unitsStyle = .abbreviated
    formatter.allowedUnits = [.day, .hour]
    formatter.maximumUnitCount = 2
    return formatter.string(from: now.timeIntervalSince(observedAt)).map { "Seen \($0) ago" }
  }

  enum Level { case normal, warning, critical }

  static func level(_ window: UsageWindow, now: Date) -> Level {
    guard case let .current(percent) = window.observation(at: now) else { return .normal }
    if percent > 95 {
      return .critical
    }
    return percent > 80 ? .warning : .normal
  }

  /// Show the most-used current window for each provider. A last-known reading comes next.
  static func representatives(_ windows: [UsageWindow], now: Date) -> [UsageWindow] {
    func rank(_ window: UsageWindow) -> Double {
      switch window.observation(at: now) {
      case let .current(percent): 101 + percent
      case let .lastKnown(percent, _): percent
      case .unknown, .reset: -1
      }
    }
    let groups = Dictionary(grouping: windows) { agentName($0.agent) }
    return groups.keys.sorted().compactMap { groups[$0]?.max { rank($0) < rank($1) } }
  }

  static func agentName(_ agent: String) -> String {
    switch agent.lowercased() {
    case let name where name.contains("claude"): "Claude"
    case let name where name.contains("codex"): "Codex"
    case let name where name.contains("gemini") || name.contains("antigravity"): "Gemini"
    default: agent.capitalized
    }
  }

  /// "weekly", "5-hour", "2-day"; "usage" when the source does not say.
  static func windowName(_ minutes: Int?) -> String {
    switch minutes {
    case 10080?: "weekly"
    case let minutes? where minutes > 0 && minutes % 1440 == 0: "\(minutes / 1440)-day"
    case let minutes? where minutes > 0 && minutes % 60 == 0: "\(minutes / 60)-hour"
    case let minutes? where minutes > 0: "\(minutes)-minute"
    default: "usage"
    }
  }

  /// For VoiceOver: "37 percent used, resets in 4 days 20 hours".
  static func spoken(_ window: UsageWindow, now: Date) -> String {
    var text: String
    switch window.observation(at: now) {
    case let .current(percent), let .lastKnown(percent, _):
      text = "\(Int(percent.rounded())) percent used"
    case .reset: return "Window reset, usage unknown"
    case .unknown: text = unknown
    }
    if let age = observationAge(window, now: now) {
      text += ", \(age)"
    }
    if let resetsAt = window.resetsAt, resetsAt > now {
      let formatter = DateComponentsFormatter()
      formatter.unitsStyle = .full
      formatter.allowedUnits = [.day, .hour, .minute]
      formatter.maximumUnitCount = 2
      if let left = formatter.string(from: resetsAt.timeIntervalSince(now)) {
        text += ", resets in \(left)"
      }
    }
    return text
  }
}
