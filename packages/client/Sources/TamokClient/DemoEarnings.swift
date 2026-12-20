import Foundation
import TamokProtocol

/// The demo host's Njunis figures: two repos billing while their agents work, so the earnings card
/// ticks on first launch and in App Review. Invented numbers.
public nonisolated struct DemoEarnings: Sendable {
  public static let hourlyRate = 2200.0
  static let today = 3412.5
  static let week = 18950.0
  static let month = 64200.0

  public let started: Date

  public init(started: Date) {
    self.started = started
  }

  public func value(at now: Date) -> Earnings {
    let elapsed = max(0, now.timeIntervalSince(started)) / 3600
    let earned = elapsed * Self.hourlyRate
    let clients = [
      Earnings.Client(
        name: "North Studio",
        amount: (1.875 + elapsed) * 1250,
        currency: "NOK",
        hours: 1.875 + elapsed,
        currentHourlyRate: 1250
      ),
      Earnings.Client(
        name: "Fjord Works",
        amount: (1.125 + elapsed) * 950,
        currency: "NOK",
        hours: 1.125 + elapsed,
        currentHourlyRate: 950
      ),
    ]
    return Earnings(
      currency: "NOK",
      todayAmount: Self.today + earned,
      weekAmount: Self.week + earned,
      monthAmount: Self.month + earned,
      currentHourlyRate: Self.hourlyRate,
      activeRepoCount: 2,
      asOf: now,
      daemonReachable: true,
      perClient: clients,
      hoursToday: 3 + 2 * elapsed,
      hoursWeek: 16.6 + 2 * elapsed,
      perRepo: .init(
        today: zip(["harbor", "atlas"], clients).map { .init(name: $0, hours: $1.hours, amounts: ["NOK": $1.amount]) },
        week: [
          .init(name: "harbor", hours: 10.6 + elapsed, amounts: ["NOK": (10.6 + elapsed) * 1250]),
          .init(name: "atlas", hours: 6 + elapsed, amounts: ["NOK": (6 + elapsed) * 950]),
        ]
      ),
      activeRepos: [
        .init(name: "harbor", clientName: "North Studio", currency: "NOK", hourlyRate: 1250),
        .init(name: "atlas", clientName: "Fjord Works", currency: "NOK", hourlyRate: 950),
      ]
    )
  }
}
