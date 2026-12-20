import Foundation

/// Long reports share one refresh every five minutes. Each successful response replaces only its own window.
struct EarningsHistory {
  struct Window {
    var roi: NjunisRoi
    /// Day ROI sampled with the same end timestamp as this window.
    var baseline: NjunisRoi?

    func dayChange(currency: String, today: Double) -> Double {
      guard let baseline else { return 0 }
      return today - EarningsCalculator.total(baseline, currency: currency)
    }
  }

  var week: Window?
  var month: Window?
  var summary: NjunisSummary?
  var lastAttempt: Date?

  func isDue(at now: Date) -> Bool {
    guard let lastAttempt else { return true }
    return !(0 ..< 300).contains(now.timeIntervalSince(lastAttempt))
  }

  mutating func rollover(from previous: EarningsWindows?, to current: EarningsWindows) {
    if previous?.week != current.week {
      week = nil
      summary = nil
    }
    if previous?.month != current.month {
      month = nil
    }
    week?.baseline = nil
    month?.baseline = nil
    lastAttempt = nil
  }
}
