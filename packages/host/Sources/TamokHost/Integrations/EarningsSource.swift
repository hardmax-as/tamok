import Foundation
import TamokProtocol

/// The local-time windows the earnings card shows: today, this week (Monday first) and this month.
public struct EarningsWindows: Sendable, Equatable {
  public var today: Date
  public var week: Date
  public var month: Date

  public static func starting(at now: Date, calendar: Calendar = EarningsWindows.calendar()) -> EarningsWindows {
    let today = calendar.startOfDay(for: now)
    let week = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? today
    let month = calendar.dateInterval(of: .month, for: now)?.start ?? today
    return EarningsWindows(today: today, week: week, month: month)
  }

  /// The host's calendar and time zone, with Monday as the first day of the week (Norwegian and ISO 8601
  /// weeks; njunis's own default `firstDayOfWeek: 1`).
  public static func calendar(timeZone: TimeZone = .current) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    calendar.firstWeekday = 2
    calendar.minimumDaysInFirstWeek = 4
    return calendar
  }
}

/// A connection's view of the earnings: the latest value (if any) and every later change.
public struct EarningsSubscription: Sendable {
  public let id: UUID
  public let current: ServerFrame?
  public let stream: AsyncStream<ServerFrame>
}

/// Polls njunis every `pollInterval` and fans `Earnings` out to connected clients.
///
/// - Hidden until the first successful read: no token file or no daemon means no frames at all, so a host
///   without njunis looks exactly like before.
/// - After `failuresBeforeUnreachable` failed status reads in a row it re-sends the last value with
///   `daemonReachable = false` and a zero rate (the app shows a red dot and stops ticking).
/// - Publishes when anything but `asOf` changes, and on every poll while the rate is above zero, so
///   clients resync at least every `pollInterval` while agents work.
/// - Never logs amounts, response bodies or the token.
public actor EarningsSource {
  public struct Configuration: Sendable {
    public var pollInterval: Duration
    public var activeWindow: Duration
    public var failuresBeforeUnreachable: Int
    public var calendar: Calendar

    public init(
      pollInterval: Duration = .seconds(15),
      activeWindow: Duration = .seconds(300),
      failuresBeforeUnreachable: Int = 3,
      calendar: Calendar = EarningsWindows.calendar()
    ) {
      self.pollInterval = pollInterval
      self.activeWindow = activeWindow
      self.failuresBeforeUnreachable = failuresBeforeUnreachable
      self.calendar = calendar
    }
  }

  private let client: NjunisClient
  private let configuration: Configuration
  private let now: @Sendable () -> Date
  private var subscribers: [UUID: AsyncStream<ServerFrame>.Continuation] = [:]
  private var pollTask: Task<Void, Never>?
  private(set) var historyTask: Task<Void, Never>?
  private var history = EarningsHistory()
  private var day: Day?
  private var windows: EarningsWindows?
  private var pollInFlight = false
  private var confirmedV1 = false
  private var frame: ServerFrame?

  private struct Day {
    var time: Date
    var status: NjunisStatus
    var roi: NjunisRoi?
    var summary: NjunisSummary?
  }

  public var latest: Earnings? {
    guard case let .earnings(value) = frame else { return nil }
    return value
  }

  public private(set) var consecutiveFailures = 0
  public private(set) var lastError: NjunisError?

  public init(
    client: NjunisClient = NjunisClient(),
    configuration: Configuration = Configuration(),
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.client = client
    self.configuration = configuration
    self.now = now
  }

  public func start() {
    guard pollTask == nil else { return }
    let interval = configuration.pollInterval
    pollTask = Task { [weak self] in
      while !Task.isCancelled {
        await self?.poll()
        try? await Task.sleep(for: interval)
      }
    }
  }

  public func stop() {
    pollTask?.cancel()
    pollTask = nil
    historyTask?.cancel()
    historyTask = nil
    history.lastAttempt = nil
    subscribers.values.forEach { $0.finish() }
    subscribers.removeAll()
  }

  public func subscribe() -> EarningsSubscription {
    let id = UUID()
    let (stream, continuation) = AsyncStream.makeStream(of: ServerFrame.self, bufferingPolicy: .bufferingNewest(4))
    subscribers[id] = continuation
    return EarningsSubscription(id: id, current: frame, stream: stream)
  }

  public func unsubscribe(_ id: UUID) {
    subscribers.removeValue(forKey: id)?.finish()
  }

  /// Version-gate every poll before reading the authenticated reports.
  public func poll() async {
    guard !pollInFlight else { return }
    pollInFlight = true
    defer { pollInFlight = false }
    guard await supportsReports(), let status = await readStatus() else { return }

    let time = now()
    let current = EarningsWindows.starting(at: time, calendar: configuration.calendar)
    if windows != current {
      historyTask?.cancel()
      historyTask = nil
      history.rollover(from: windows, to: current)
      day = nil
      windows = current
    }
    let roi = try? await client.roi(from: current.today, to: time)
    let summary = try? await client.summary(from: current.today, to: time)
    guard !Task.isCancelled else { return }
    day = Day(time: time, status: status, roi: roi ?? day?.roi, summary: summary ?? day?.summary)
    publishDay()
    refreshHistoryIfDue(current, at: time, baseline: roi)
  }

  private func supportsReports() async -> Bool {
    do {
      let version = try await client.apiVersion()
      confirmedV1 = version == 1
      if confirmedV1 {
        return true
      }
      historyTask?.cancel()
      historyTask = nil
      history = EarningsHistory()
      day = nil
      windows = nil
      consecutiveFailures = 0
      lastError = nil
      let unsupported = ServerFrame.earningsUnsupported(apiVersion: version)
      if frame != unsupported {
        broadcast(unsupported)
      }
    } catch {
      lastError = error
      // A failed health check alone says nothing about status. Probe only a previously compatible daemon.
      if confirmedV1 {
        _ = await readStatus()
      }
    }
    return false
  }

  private func readStatus() async -> NjunisStatus? {
    do {
      let status = try await client.status()
      consecutiveFailures = 0
      lastError = nil
      return status
    } catch {
      recordFailure(error)
      return nil
    }
  }

  private func refreshHistoryIfDue(_ windows: EarningsWindows, at time: Date, baseline: NjunisRoi?) {
    guard historyTask == nil, history.isDue(at: time) else { return }
    history.lastAttempt = time
    historyTask = Task { [weak self] in
      await self?.loadHistory(windows, at: time, baseline: baseline)
    }
  }

  private func loadHistory(_ windows: EarningsWindows, at time: Date, baseline: NjunisRoi?) async {
    let week = try? await client.roi(from: windows.week, to: time, window: .history)
    guard !Task.isCancelled else { return }
    let summary = try? await client.summary(from: windows.week, to: time, window: .history)
    guard !Task.isCancelled else { return }
    if let week {
      history.week = .init(roi: week, baseline: baseline)
    }
    if let summary {
      history.summary = summary
    }
    publishDay()
    let month = try? await client.roi(from: windows.month, to: time, window: .history)
    guard !Task.isCancelled else { return }
    if let month {
      history.month = .init(roi: month, baseline: baseline)
    }
    publishDay()
    historyTask = nil
  }

  private func publishDay() {
    guard consecutiveFailures == 0, let day, let today = day.roi,
          var value = EarningsCalculator.compute(
            month: history.month?.roi, week: history.week?.roi, today: today, status: day.status,
            activeWindow: configuration.activeWindow, previousCurrency: latest?.currency ?? "XXX", asOf: day.time
          ) else { return }
    value.weekAmount += history.week?.dayChange(currency: value.currency, today: value.todayAmount) ?? 0
    value.weekAmount = max(0, value.weekAmount)
    value.monthAmount += history.month?.dayChange(currency: value.currency, today: value.todayAmount) ?? 0
    value.monthAmount = max(0, value.monthAmount)
    value.hoursToday = day.summary.map { $0.totalMs / 3_600_000 }
    value.hoursWeek = history.summary.map { $0.totalMs / 3_600_000 }
    let billedWeek = history.week.map { EarningsCalculator.billed($0.roi) } ?? []
    if day.summary != nil || history.summary != nil {
      value.perRepo = .init(
        today: day.summary.map { EarningsCalculator.repos($0, billed: EarningsCalculator.billed(today)) } ?? [],
        week: history.summary.map { EarningsCalculator.repos($0, billed: billedWeek) } ?? []
      )
    }
    value.limitDetails()
    if latest != value {
      publish(value)
    }
  }

  private func recordFailure(_ error: NjunisError) {
    consecutiveFailures += 1
    lastError = error
    guard consecutiveFailures >= configuration.failuresBeforeUnreachable, var stale = latest,
          stale.daemonReachable
    else { return }
    stale.daemonReachable = false
    stale.currentHourlyRate = 0
    stale.activeRepoCount = 0
    stale.activeRepos = []
    stale.perClient = stale.perClient?.map { client in
      var copy = client
      copy.currentHourlyRate = nil
      return copy
    }
    publish(stale)
  }

  private func publish(_ earnings: Earnings) {
    let changed = latest.map { Self.withoutTime($0) != Self.withoutTime(earnings) } ?? true
    frame = .earnings(earnings)
    guard changed || earnings.currentHourlyRate > 0 else { return }
    broadcast(.earnings(earnings))
  }

  private func broadcast(_ value: ServerFrame) {
    frame = value
    for continuation in subscribers.values {
      continuation.yield(value)
    }
  }

  private static func withoutTime(_ earnings: Earnings) -> Earnings {
    var copy = earnings
    copy.asOf = .distantPast
    return copy
  }
}
