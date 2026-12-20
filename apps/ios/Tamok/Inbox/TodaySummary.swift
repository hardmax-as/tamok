import Foundation
import TamokClient
import TamokProtocol

/// What the Today view shows: how much agents did today and how often they needed you. Every figure is optional;
/// the host sends them (`TodayStats`, TAM-49). Unknown figures read "—"; an unanswered day has its own label.
nonisolated struct TodaySummary: Equatable, Sendable {
  /// Agent working time today: the union of every session's working time, so parallel agents count once.
  var agentTime: TimeInterval?
  var agentHours: TimeInterval?
  var agentCount: Int?
  var lowerBound = false
  var activeIntervals: [DateInterval]?
  /// Sessions that were active today.
  var sessionsActive: Int?
  /// How many times a session waited for you today.
  var neededYou: Int?
  var answers: Int?
  /// The median time from "needs you" to the session's next working or idle state.
  var medianAnswer: TimeInterval?
  /// A valid stats frame with no median means that no wait has been answered today.
  var hasNoAnswers = false

  var medianAnswerLabel: String {
    hasNoAnswers ? "No answers yet" : TodayFormat.duration(medianAnswer)
  }

  var spokenMedianAnswer: String {
    hasNoAnswers ? "No answers yet" : TodayFormat.spokenDuration(medianAnswer)
  }

  /// Nothing known yet: every figure is "—".
  static let empty = TodaySummary()

  init(
    agentTime: TimeInterval? = nil,
    agentHours: TimeInterval? = nil, agentCount: Int? = nil,
    sessionsActive: Int? = nil,
    neededYou: Int? = nil,
    medianAnswer: TimeInterval? = nil
  ) {
    self.agentTime = agentTime
    self.agentHours = agentHours
    self.agentCount = agentCount
    self.sessionsActive = sessionsActive
    self.neededYou = neededYou
    self.medianAnswer = medianAnswer
  }

  /// The host's figures at `now`: agent time counts up from when they arrived while an agent works. No stats
  /// (an older host, or not sent yet) is `empty`.
  init(stats: TodayStats?, receivedAt: Date?, now: Date) {
    guard let stats else {
      self = .empty
      return
    }
    self.init(
      agentTime: TodayStatsSanitizer.agentSeconds(stats, receivedAt: receivedAt ?? now, now: now),
      agentHours: stats.agentHoursSeconds.map {
        $0 + Double(stats.workingNow) * min(86400, max(0, now.timeIntervalSince(receivedAt ?? now)))
      },
      agentCount: stats.agentCount, sessionsActive: stats.sessionsActive,
      neededYou: stats.neededYou,
      medianAnswer: stats.medianAnswerSeconds
    )
    answers = stats.answerCount ?? (stats.medianAnswerSeconds == nil ? 0 : nil)
    hasNoAnswers = stats.medianAnswerSeconds == nil
    lowerBound = stats.isLowerBound == true
    activeIntervals = stats.activeIntervals
    if stats.workingNow > 0 {
      activeIntervals?.append(DateInterval(
        start: stats.asOf,
        duration: min(86400, max(0, now.timeIntervalSince(receivedAt ?? now)))
      ))
    }
  }
}

/// One machine's day for the Today card (TAM-55).
nonisolated struct TodayMachine: Identifiable, Equatable, Sendable {
  var id: String
  var name: String
  var stats: TodayStats?
  var receivedAt: Date?

  func summary(at now: Date) -> TodaySummary {
    TodaySummary(stats: stats, receivedAt: receivedAt, now: now)
  }
}

extension TodaySummary {
  /// Sum agent-hours and counts across hosts. Active needs the union in absolute time.
  /// Weight the per-host answer medians by the number of waits each host observed.
  static func combined(_ summaries: [TodaySummary]) -> TodaySummary {
    guard summaries.count > 1 else { return summaries.first ?? .empty }
    func sum<T: AdditiveArithmetic>(_ values: [T?]) -> T? {
      let known = values.compactMap(\.self)
      return known.isEmpty ? nil : known.reduce(.zero) { $0 + $1 }
    }
    var result = TodaySummary(
      agentTime: combinedActive(summaries),
      agentHours: sum(summaries.map(\.agentHours)), agentCount: sum(summaries.map(\.agentCount)),
      sessionsActive: sum(summaries.map(\.sessionsActive)),
      neededYou: sum(summaries.map(\.neededYou)),
      medianAnswer: weightedMedian(summaries.compactMap { summary in
        summary.medianAnswer.map { ($0, max(summary.neededYou ?? 1, 1)) }
      })
    )
    if summaries.allSatisfy({ $0.answers != nil }) {
      result.answers = sum(summaries.map(\.answers))
    }
    result.hasNoAnswers = summaries.allSatisfy(\.hasNoAnswers)
    result.lowerBound = result.agentHours != nil && summaries.contains {
      $0.lowerBound || ($0.agentTime != nil && $0.agentHours == nil)
    }
    return result
  }

  private static func combinedActive(_ summaries: [TodaySummary]) -> Double? {
    let reporting = summaries.filter { $0.agentTime != nil }
    guard reporting.count > 1 else { return reporting.first?.agentTime }
    guard reporting.allSatisfy({ $0.activeIntervals != nil }) else { return nil }
    var end = Date.distantPast
    var total = 0.0
    for span in reporting.flatMap({ $0.activeIntervals ?? [] }).sorted(by: { $0.start < $1.start }) {
      total += max(0, span.end.timeIntervalSince(max(span.start, end)))
      end = max(end, span.end)
    }
    return total
  }

  static func weightedMedian(_ values: [(value: TimeInterval, weight: Int)]) -> TimeInterval? {
    let sorted = values.sorted { $0.value < $1.value }
    let total = sorted.reduce(0) { $0 + $1.weight }
    guard total > 0 else { return nil }
    var seen = 0
    for item in sorted {
      seen += item.weight
      if seen * 2 >= total {
        return item.value
      }
    }
    return sorted.last?.value
  }
}

/// How the Today view writes its figures.
nonisolated enum TodayFormat {
  static let missing = "—"

  /// "4 h 12 min", "38 min", "1 min 40 s", "45 s"; "—" when unknown.
  static func duration(_ seconds: TimeInterval?) -> String {
    guard let seconds, seconds.isFinite, seconds >= 0 else {
      return missing
    }
    let total = Int(seconds.rounded())
    let hours = total / 3600
    let minutes = total % 3600 / 60
    let rest = total % 60
    if hours > 0 {
      return minutes > 0 ? "\(hours) h \(minutes) min" : "\(hours) h"
    }
    if minutes >= 10 || (minutes > 0 && rest == 0) {
      return "\(minutes) min"
    }
    if minutes > 0 {
      return "\(minutes) min \(rest) s"
    }
    return "\(rest) s"
  }

  /// "6", "None yet" for zero; "—" when unknown.
  static func count(_ value: Int?) -> String {
    guard let value, value >= 0 else { return missing }
    return value == 0 ? "None yet" : String(value)
  }

  /// "9×", "None yet" for zero; "—" when unknown.
  static func times(_ value: Int?) -> String {
    guard let value, value >= 0 else { return missing }
    return value == 0 ? "None yet" : "\(value)×"
  }

  /// The spoken form for VoiceOver: "4 hours 12 minutes"; "unknown" when missing.
  static func spokenDuration(_ seconds: TimeInterval?) -> String {
    guard let seconds, seconds.isFinite, seconds >= 0 else {
      return "unknown"
    }
    let formatter = DateComponentsFormatter()
    formatter.unitsStyle = .full
    formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute, .second]
    return formatter.string(from: seconds.rounded()) ?? duration(seconds)
  }
}
