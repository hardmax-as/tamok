import Foundation
import TamokProtocol

extension TodayLedger {
  func stats(at now: Date, titles: [String: String] = [:]) -> TodayStats {
    var sessions = bySession ?? [:]
    for (key, start) in workingSince {
      sessions[key] = Self.merged((sessions[key] ?? []) + [Interval(start: max(start, dayStart), end: now)])
    }
    let seconds = sessions.mapValues { intervals in
      intervals.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }
    }
    let attributed = Self.merged(sessions.values.flatMap(\.self))
    let union = Self.merged(worked + attributed)
    let activeSeconds = union.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }
    let knownSeconds = attributed.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }
    // Only one worker can be inferred for any uncovered part of a v1 union.
    var stats = TodayStats(
      dayStart: dayStart, agentSeconds: activeSeconds,
      agentHoursSeconds: seconds.values.reduce(0, +) + max(0, activeSeconds - knownSeconds),
      agentCount: seconds.count,
      sessionsActive: active.count, neededYou: neededYou, medianAnswerSeconds: Self.median(answers),
      workingNow: workingSince.count, asOf: now
    )
    stats.answerCount = knownAnswerCount
    stats.isLowerBound = (incompleteWork == true || !worked.isEmpty) ? true : nil
    func name(_ key: String) -> String {
      titles[key] ?? "\(labels?[key]?.agent.capitalized ?? "Agent") · \(key.prefix(6))"
    }
    stats.topSessions = seconds.sorted(by: Self.rank).prefix(8).map { .init(name: name($0.key), seconds: $0.value) }
    var repos: [String: Double] = [:]
    for (key, duration) in seconds {
      repos[labels?[key]?.repo ?? "Unassigned", default: 0] += duration
    }
    stats.repositories = repos.sorted(by: Self.rank).prefix(256).map { .init(name: $0.key, seconds: $0.value) }
    stats.waits = (waitLog ?? []).suffix(256).reversed().map {
      .init(name: name($0.name), since: $0.since, answerSeconds: $0.answerSeconds, pending: $0.pending)
    }
    if union.count <= 1024 {
      stats.activeIntervals = union.map { DateInterval(start: $0.start, end: $0.end) }
    }
    return stats
  }

  private static func rank(_ lhs: (key: String, value: Double), _ rhs: (key: String, value: Double)) -> Bool {
    lhs.value == rhs.value ? lhs.key < rhs.key : lhs.value > rhs.value
  }

  mutating func label(_ key: String, agent: String, repo: String?) {
    guard labels?[key] != nil || (labels?.count ?? 0) < Self.maxActive else { return }
    if labels == nil {
      labels = [:]
    }
    let name = repo?.oneLine(limit: 64) ?? labels?[key]?.repo
    let label = Label(agent: agent.oneLine(limit: 24), repo: name)
    if labels?[key] != label {
      labels?[key] = label
    }
  }
}
