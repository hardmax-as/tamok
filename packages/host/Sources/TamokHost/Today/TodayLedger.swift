import Foundation
import TamokProtocol

/// The day's agent figures (TAM-49), from live transitions and completed turns in local records.
/// Pure value type; `TodayTracker` feeds it, persists it and publishes `stats(at:)`.
///
/// Keys are opaque per-session keys (the tracker uses `PushReference`, a hash of the session id), so the
/// file on disk names no session.
///
/// - Agent time: the union of every session's working intervals since `dayStart`, so parallel agents
///   count once. Closed intervals are merged as they close; open ones run to "now".
/// - Active: a session that was working or needed you today.
/// - Needed you: entries into "needs you" (a change of reason within one wait is the same wait).
/// - Answer time: from entering "needs you" to the next working or idle state. Done, failed, unknown or a
///   removed session end the wait without an answer.
struct TodayLedger: Codable, Equatable, Sendable {
  struct Interval: Codable, Equatable, Sendable {
    var start: Date
    var end: Date
  }

  /// Caps so a flapping source cannot grow the file without bound.
  static let maxAnswers = 2000
  static let maxActive = 5000
  static let maxIntervals = 2000
  static let maxDayIntervals = 30000

  private(set) var dayStart: Date
  /// Closed working intervals today: sorted, merged, inside the day.
  private(set) var worked: [Interval] = []
  // Optional for ledgers written before per-session accounting. Their union remains in worked.
  /// Sticky for this local day when a read or retention budget may have omitted work.
  var incompleteWork: Bool?
  var bySession: [String: [Interval]]?
  var labels: [String: Label]?
  var waitLog: [TodayStats.Wait]?
  struct Label: Codable, Equatable, Sendable {
    var agent: String
    var repo: String?
  }

  private(set) var active: Set<String> = []
  private(set) var neededYou = 0
  /// Optional for persisted ledgers that kept only the latest answer durations.
  var answerCount: Int?
  /// Answer times today, in seconds, in the order they happened.
  private(set) var answers: [Double] = []
  /// Sessions working now, and since when (clipped to `dayStart`).
  private(set) var workingSince: [String: Date] = [:]
  /// Sessions waiting for the user now, and since when (not clipped: a wait may span midnight).
  private(set) var needsYouSince: [String: Date] = [:]
  /// The last time the host knew these open states were true. After a restart, open work is closed here.
  var savedAt: Date

  init(dayStart: Date) {
    self.dayStart = dayStart
    answerCount = 0
    savedAt = dayStart
  }

  // MARK: Transitions

  /// One session's state at `time`. Repeating the current state changes nothing.
  mutating func observe(_ key: String, _ state: SessionState, at time: Date, calendar: Calendar) {
    roll(to: time, calendar: calendar)
    switch state {
    case .working:
      if workingSince[key] == nil {
        workingSince[key] = max(time, dayStart)
      }
      markActive(key)
      answer(key, at: time)
    case .needsYou:
      closeWork(key, at: time)
      if needsYouSince[key] == nil {
        needsYouSince[key] = time
        neededYou += 1
        recordWait(key, at: time)
      }
      markActive(key)
    case .idle:
      closeWork(key, at: time)
      answer(key, at: time)
    case .done, .failed, .unknown:
      closeWork(key, at: time)
      finishWait(key, answer: nil)
    }
  }

  /// The session is gone: its work ends now, an open wait ends unanswered.
  mutating func remove(_ key: String, at time: Date, calendar: Calendar) {
    observe(key, .unknown, at: time, calendar: calendar)
  }

  /// A full list (the registry's snapshot): every session's state, and the end of every open state for a
  /// session that is no longer listed or no longer in it. A wait that ended while the host was not looking
  /// is dropped, because its answer time is unknown.
  mutating func baseline(_ states: [String: SessionState], at time: Date, calendar: Calendar) {
    roll(to: time, calendar: calendar)
    for key in needsYouSince.keys where !Self.isNeedsYou(states[key]) {
      finishWait(key, answer: nil)
    }
    for key in workingSince.keys where states[key] != .working {
      closeWork(key, at: time)
    }
    for (key, state) in states.sorted(by: { $0.key < $1.key }) {
      observe(key, state, at: time, calendar: calendar)
    }
  }

  /// After a host restart: work that was open when the host stopped is closed at `savedAt`, the last time
  /// the host knew it was still running. The next snapshot reopens what still runs.
  mutating func resumeAfterRestart() {
    for key in workingSince.keys {
      closeWork(key, at: max(savedAt, dayStart))
    }
  }

  /// Starts a new day when `time` is past midnight: today's figures restart, work still running counts
  /// from midnight, and waits still open carry over (their answer counts on the day it happens).
  mutating func roll(to time: Date, calendar: Calendar) {
    guard let next = calendar.date(byAdding: .day, value: 1, to: dayStart), time >= next else { return }
    dayStart = calendar.startOfDay(for: time)
    worked = []
    incompleteWork = nil
    bySession = nil
    labels = labels?.filter { workingSince[$0.key] != nil || needsYouSince[$0.key] != nil }
    waitLog = needsYouSince.map { .init(name: $0.key, since: $0.value, answerSeconds: nil, pending: true) }

    neededYou = 0
    answerCount = 0
    answers = []
    workingSince = workingSince.mapValues { _ in dayStart }
    active = Set(workingSince.keys).union(needsYouSince.keys)
  }

  // MARK: Figures

  static func median(_ values: [Double]) -> Double? {
    guard !values.isEmpty else { return nil }
    let sorted = values.sorted()
    let middle = sorted.count / 2
    return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
  }

  static func merged(_ intervals: [Interval]) -> [Interval] {
    var result: [Interval] = []
    for interval in intervals.sorted(by: { $0.start < $1.start }) where interval.end > interval.start {
      if let last = result.last, interval.start <= last.end {
        result[result.count - 1].end = max(last.end, interval.end)
      } else {
        result.append(interval)
      }
    }
    return result
  }

  // MARK: Helpers

  private static func isNeedsYou(_ state: SessionState?) -> Bool {
    if case .needsYou = state {
      return true
    }
    return false
  }

  private mutating func markActive(_ key: String) {
    if active.count < Self.maxActive {
      active.insert(key)
    }
  }

  private mutating func closeWork(_ key: String, at time: Date) {
    guard let start = workingSince.removeValue(forKey: key) else { return }
    let end = max(time, dayStart)
    guard end > start else { return }
    merge([Interval(start: start, end: end)], for: key, at: time)
  }

  /// Enrichment may identify an already observed pane later, including across an upgrade.
  mutating func adopt(_ fallback: String, as key: String) {
    guard active.remove(fallback) != nil || needsYouSince[fallback] != nil else { return }
    markActive(key)
    if let since = workingSince.removeValue(forKey: fallback) {
      workingSince[key] = min(workingSince[key] ?? since, since)
    }
    if let since = needsYouSince.removeValue(forKey: fallback) {
      needsYouSince[key] = since
    }
    if let prior = bySession?.removeValue(forKey: fallback) {
      let united = Self.merged((bySession?[key] ?? []) + prior)
      bySession?[key] = united
    }
    for index in (waitLog ?? []).indices where waitLog?[index].name == fallback {
      waitLog?[index].name = key
    }
    labels?[fallback] = nil
  }

  mutating func merge(_ intervals: [Interval], for key: String, at time: Date) {
    let clipped = intervals.compactMap { interval -> Interval? in
      let start = max(interval.start, dayStart)
      let end = min(interval.end, time)
      return end > start ? Interval(start: start, end: end) : nil
    }
    guard !clipped.isEmpty else { return }
    guard active.contains(key) || active.count < Self.maxActive else {
      incompleteWork = true
      return
    }
    markActive(key)
    if bySession == nil {
      bySession = [:]
    }
    let merged = Self.merged((bySession?[key] ?? []) + clipped)
    let used = bySession?.values.reduce(0) { $0 + $1.count } ?? 0
    let free = Self.maxDayIntervals - used + (bySession?[key]?.count ?? 0)
    let capacity = max(0, min(free, Self.maxIntervals))
    if merged.count > capacity {
      incompleteWork = true
    }
    bySession?[key] = Array(merged.suffix(capacity))
  }

  private mutating func recordWait(_ key: String, at time: Date) {
    if waitLog == nil {
      waitLog = []
    }
    waitLog?.append(.init(name: key, since: time, answerSeconds: nil, pending: true))
    if (waitLog?.count ?? 0) > Self.maxAnswers {
      waitLog?.removeFirst()
    }
  }

  private mutating func finishWait(_ key: String, answer: Double?) {
    guard let since = needsYouSince.removeValue(forKey: key),
          let index = waitLog?.lastIndex(where: { $0.name == key && $0.since == since && $0.pending })
    else { return }
    waitLog?[index].pending = false
    waitLog?[index].answerSeconds = answer
  }

  var knownAnswerCount: Int? {
    answerCount ?? (answers.count < Self.maxAnswers ? answers.count : nil)
  }

  private mutating func answer(_ key: String, at time: Date) {
    guard let since = needsYouSince[key] else { return }
    finishWait(key, answer: max(0, time.timeIntervalSince(since)))
    answerCount = knownAnswerCount.map { $0 + 1 }
    answers.append(max(0, time.timeIntervalSince(since)))
    if answers.count > Self.maxAnswers {
      answers.removeFirst(answers.count - Self.maxAnswers)
    }
  }
}
