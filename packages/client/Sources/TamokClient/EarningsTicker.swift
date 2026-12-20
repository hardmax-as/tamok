import Foundation
import TamokProtocol

/// The live earnings figures between host frames.
///
/// The host reads Njunis every 15 s; in between, the app adds `currentHourlyRate × elapsed` so the
/// figure ticks every second while agents work. Rules (docs/BRIEF.md "Money earned, live"):
/// - Monotonic: within one day (week, month) a shown figure never goes down. A frame lower than what is
///   on screen holds the figure until the extrapolation from that frame catches up; a higher one jumps up.
/// - Rollover: at local midnight (Monday, the 1st) the floor resets; until the next frame the new period
///   starts at `rate × time since the boundary`.
/// - No extrapolation past `maxExtrapolation` after the last frame (a dropped connection must not keep
///   counting), and none when the host says Njunis is unreachable.
public nonisolated struct EarningsTicker: Sendable {
  public enum Window: CaseIterable, Sendable {
    case today, week, month
  }

  public struct Reading: Equatable, Sendable {
    public var currency: String
    public var today: Double
    public var week: Double
    public var month: Double
    /// The rate being added right now (0 when not ticking).
    public var hourlyRate: Double
    public var activeRepoCount: Int
    public var daemonReachable: Bool

    public var isTicking: Bool {
      hourlyRate > 0
    }
  }

  /// How long after the last frame the figure keeps growing (six missed host polls).
  public static let maxExtrapolation: TimeInterval = 90

  private let calendar: Calendar
  private var base: Earnings?
  private var receivedAt = Date.distantPast
  private var floors: [Window: (period: Date, value: Double)] = [:]

  public init(calendar: Calendar = EarningsTicker.calendar()) {
    self.calendar = calendar
  }

  /// The host's week starts on Monday (Njunis's default); the app must agree on period boundaries.
  public static func calendar(timeZone: TimeZone = .current) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    calendar.firstWeekday = 2
    calendar.minimumDaysInFirstWeek = 4
    return calendar
  }

  public var earnings: Earnings? {
    base
  }

  /// A new frame from the host. Keeps the floors, so nothing on screen moves backwards.
  public mutating func update(_ earnings: Earnings, receivedAt: Date) {
    if base?.currency != earnings.currency {
      floors.removeAll()
    }
    base = earnings
    self.receivedAt = receivedAt
  }

  /// The figures to show at `now`, or nil before the first frame.
  public mutating func reading(at now: Date) -> Reading? {
    guard let base else { return nil }
    let elapsed = max(0, now.timeIntervalSince(receivedAt))
    let extrapolating = base.daemonReachable && base.currentHourlyRate > 0 && elapsed < Self.maxExtrapolation
    let rate = extrapolating ? base.currentHourlyRate : 0
    let growth = min(elapsed, Self.maxExtrapolation)
    var values: [Window: Double] = [:]
    for window in Window.allCases {
      let period = start(of: window, at: now)
      let raw: Double = if start(of: window, at: base.asOf) == period {
        amount(base, window) + base.liveRate * growth / 3600
      } else {
        // A new period began after the frame was read: only the time since the boundary counts.
        base.liveRate * min(growth, max(0, now.timeIntervalSince(period))) / 3600
      }
      let floor = floors[window].flatMap { $0.period == period ? $0.value : nil } ?? 0
      let value = max(floor, raw)
      floors[window] = (period, value)
      values[window] = value
    }
    return Reading(
      currency: base.currency,
      today: values[.today] ?? 0,
      week: values[.week] ?? 0,
      month: values[.month] ?? 0,
      hourlyRate: rate,
      activeRepoCount: base.daemonReachable ? base.activeRepoCount : 0,
      daemonReachable: base.daemonReachable
    )
  }

  private func amount(_ earnings: Earnings, _ window: Window) -> Double {
    switch window {
    case .today: earnings.todayAmount
    case .week: earnings.weekAmount
    case .month: earnings.monthAmount
    }
  }

  private func start(of window: Window, at date: Date) -> Date {
    switch window {
    case .today: calendar.startOfDay(for: date)
    case .week: calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? calendar.startOfDay(for: date)
    case .month: calendar.dateInterval(of: .month, for: date)?.start ?? calendar.startOfDay(for: date)
    }
  }
}

private nonisolated extension Earnings {
  /// The rate the ticker may add: zero when the host cannot reach Njunis.
  var liveRate: Double {
    daemonReachable ? currentHourlyRate : 0
  }
}

/// Validation of an untrusted earnings frame: finite, non-negative, plausible values only.
public nonisolated enum EarningsSanitizer {
  /// Above this the rate is treated as garbage (it would be more than 1 M per hour).
  public static let maxHourlyRate = 1_000_000.0
  public static let maxAmount = 1_000_000_000_000.0

  public static func sanitized(_ earnings: Earnings) -> Earnings? {
    let currency = earnings.currency.uppercased()
    guard (3 ... 8).contains(currency.count), currency.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
    let amounts = [earnings.todayAmount, earnings.weekAmount, earnings.monthAmount]
    guard amounts.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= maxAmount }) else { return nil }
    var copy = earnings
    copy.limitDetails()
    copy.currency = currency
    let rate = earnings.currentHourlyRate
    copy.currentHourlyRate = rate.isFinite && rate >= 0 && rate <= maxHourlyRate ? rate : 0
    copy.activeRepoCount = min(max(0, earnings.activeRepoCount), 999)
    return copy
  }
}
