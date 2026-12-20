import Foundation
import TamokProtocol

/// Turns njunis's answers into one `Earnings`. Pure, so the rules are tested directly.
///
/// - Currency: the one with the largest billed total this month (ties: alphabetical), else the previous
///   frame's. Amounts in other currencies are left out: there is no exchange rate to guess.
/// - Amounts: the sum of `/roi` `billedAmount` over the rows in that currency, per window.
/// - Current rates come from today's priced rows, with cached history for a repo that has only just become active.
///   Multiple active sessions in one repo count once.
public enum EarningsCalculator {
  public static let maxRows = 10000

  public static func compute(
    month: NjunisRoi?,
    week: NjunisRoi?,
    today: NjunisRoi,
    status: NjunisStatus,
    activeWindow: Duration = .seconds(300),
    previousCurrency: String? = nil,
    asOf: Date
  ) -> Earnings? {
    let todayRows = billed(today)
    let monthRows = month.map(billed) ?? []
    let weekRows = week.map(billed) ?? []
    let currencyRows = monthRows.isEmpty ? todayRows : monthRows
    let currencyTotals = Dictionary(grouping: currencyRows, by: \.currency)
      .mapValues { $0.reduce(0) { $0 + $1.amount } }
    let top = currencyTotals.max { lhs, rhs in lhs.value == rhs.value ? lhs.key > rhs.key : lhs.value < rhs.value }
    guard let currency = top?.key ?? previousCurrency else { return nil }

    let active = earningRepos(
      status: status,
      rowsByWindow: [todayRows, monthRows, weekRows],
      activeWindow: activeWindow,
      asOf: asOf
    )
    let headline = active.filter { $0.currency == currency }
    let missing: [Earnings.Period] = (week == nil ? [.week] : []) + (month == nil ? [.month] : [])
    return Earnings(
      currency: currency,
      todayAmount: total(today, currency: currency),
      weekAmount: week.map { total($0, currency: currency) } ?? 0,
      monthAmount: month.map { total($0, currency: currency) } ?? 0,
      currentHourlyRate: headline.reduce(0) { $0 + $1.hourlyRate },
      activeRepoCount: headline.count,
      asOf: asOf,
      daemonReachable: true,
      perClient: clients(todayRows, active: active),
      activeRepos: Array(active.prefix(Earnings.maxDetailRows)),
      unavailablePeriods: missing.isEmpty ? nil : missing
    )
  }

  struct BilledRow {
    var client: String?
    var repo: String
    var hours: Double
    var amount: Double
    var currency: String
  }

  /// Rows with a finite, non-negative billed amount and a currency; everything else is not billable.
  static func billed(_ roi: NjunisRoi) -> [BilledRow] {
    roi.rows.prefix(maxRows).compactMap { row in
      guard let amount = row.billedAmount, amount.isFinite, amount >= 0,
            let currency = row.billedCurrency?.uppercased(), (3 ... 8).contains(currency.count),
            row.unionMs.isFinite, row.unionMs >= 0
      else { return nil }
      return BilledRow(
        client: row.clientName,
        repo: row.repoName,
        hours: row.unionMs / 3_600_000,
        amount: amount,
        currency: currency
      )
    }
  }

  static func total(_ roi: NjunisRoi, currency: String) -> Double {
    billed(roi).filter { $0.currency == currency }.reduce(0) { $0 + $1.amount }
  }
}
