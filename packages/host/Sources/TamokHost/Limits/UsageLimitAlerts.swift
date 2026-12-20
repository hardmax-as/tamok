import Foundation
import TamokProtocol

/// Which usage-limit pushes a new reading deserves (TAM-45): one at 80 % and one at 95 % of a window, and
/// one when a window that reached 95 % resets. Pure; `UsageLimitNotifier` sends what it returns.
///
/// - The first reading is a baseline: levels already passed when the host starts do not push.
/// - A level pushes at most once per window period (a new `resetsAt` arms the levels again); jumping past
///   both levels at once sends only 95 %.
/// - The reset push fires when the clock passes the window's last known `resetsAt`, even though the source
///   then reports the window as unknown.
/// - At most `maxPerHour` limit pushes per hour in total, so a flapping source cannot buzz the phone.
struct UsageLimitAlerts {
  enum Kind: Equatable {
    case reached(Int)
    case reset
  }

  struct Alert: Equatable {
    var kind: Kind
    var window: UsageWindow
  }

  static let levels = [80, 95]
  static let maxPerHour = 4
  /// `resetsAt` values closer than this are the same period (Claude's carry microsecond jitter).
  static let samePeriodTolerance: TimeInterval = 120

  private struct Tracked {
    var window: UsageWindow
    var percent: Double
    var resetsAt: Date?
    var fired: Int
  }

  private var tracked: [String: Tracked] = [:]
  private var baselined = false
  private var sent: [Date] = []

  mutating func evaluate(_ windows: [UsageWindow], now: Date) -> [Alert] {
    var alerts: [Alert] = []
    // Resets first: a window whose period ended.
    for (id, entry) in tracked.sorted(by: { $0.key < $1.key }) {
      guard let resetsAt = entry.resetsAt, now >= resetsAt else { continue }
      tracked[id] = nil
      if baselined, entry.percent >= Double(Self.levels.last ?? 95) {
        alerts.append(Alert(kind: .reset, window: entry.window))
      }
    }
    for window in windows {
      guard case let .current(percent) = window.observation(at: now) else { continue }
      let level = Self.levels.last { Double($0) <= percent } ?? 0
      var entry = tracked[window.id]
        ?? Tracked(window: window, percent: percent, resetsAt: window.resetsAt, fired: baselined ? 0 : level)
      if !Self.samePeriod(entry.resetsAt, window.resetsAt) {
        entry.fired = 0
      }
      if level > entry.fired {
        entry.fired = level
        alerts.append(Alert(kind: .reached(level), window: window))
      }
      entry.window = window
      entry.percent = percent
      entry.resetsAt = window.resetsAt
      tracked[window.id] = entry
    }
    baselined = true
    return limited(alerts, now: now)
  }

  private mutating func limited(_ alerts: [Alert], now: Date) -> [Alert] {
    sent = sent.filter { now.timeIntervalSince($0) < 3600 }
    let allowed = Array(alerts.prefix(max(0, Self.maxPerHour - sent.count)))
    sent += allowed.map { _ in now }
    return allowed
  }

  private static func samePeriod(_ lhs: Date?, _ rhs: Date?) -> Bool {
    switch (lhs, rhs) {
    case let (lhs?, rhs?): abs(lhs.timeIntervalSince(rhs)) < samePeriodTolerance
    case (nil, nil): true
    default: false
    }
  }
}
