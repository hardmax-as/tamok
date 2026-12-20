import Foundation
import TamokProtocol

extension EarningsCalculator {
  struct ClientKey: Hashable {
    var name: String
    var currency: String
  }

  static func earningRepos(
    status: NjunisStatus, rowsByWindow: [[BilledRow]], activeWindow: Duration, asOf: Date
  ) -> [Earnings.ActiveRepo] {
    let now = status.generatedAt > 0 ? status.generatedAt : asOf.timeIntervalSince1970 * 1000
    let windowMs = Double(activeWindow.components.seconds) * 1000
    let names = Set(status.activeSessions.prefix(maxRows).filter {
      (0 ..< windowMs).contains(now - $0.lastActivityTs)
    }.map(\.repoName))
    let prices = rowsByWindow.map { rows in
      Dictionary(grouping: rows.filter { names.contains($0.repo) && $0.hours > 0 }, by: \.repo)
    }
    var result: [Earnings.ActiveRepo] = []
    for name in names.sorted() {
      guard let rows = prices.lazy.compactMap({ $0[name] }).first else { continue }
      let namesForRepo = Set(rows.map(\.client))
      let client = namesForRepo.count == 1 ? rows.first?.client : nil
      let byCurrency = Dictionary(grouping: rows, by: \.currency)
      for currency in byCurrency.keys.sorted() {
        guard let group = byCurrency[currency] else { continue }
        let rate = group.reduce(0) { $0 + $1.amount } / group.reduce(0) { $0 + $1.hours }
        guard rate.isFinite, rate > 0 else { continue }
        // Status gives only the display name for this join. A shared basename can make the client ambiguous.
        result.append(.init(
          name: name,
          clientName: client,
          currency: currency,
          hourlyRate: rate
        ))
      }
    }
    return result
  }

  static func clients(_ rows: [BilledRow], active: [Earnings.ActiveRepo] = []) -> [Earnings.Client] {
    var clients: [ClientKey: Earnings.Client] = [:]
    for row in rows {
      guard let name = row.client else { continue }
      let key = ClientKey(name: name, currency: row.currency)
      var client = clients[key] ?? Earnings.Client(name: name, amount: 0, currency: row.currency, hours: 0)
      client.hours += row.hours
      client.amount += row.amount
      clients[key] = client
    }
    for repo in active {
      guard let name = repo.clientName else { continue }
      let key = ClientKey(name: name, currency: repo.currency)
      var client = clients[key] ?? Earnings.Client(name: name, amount: 0, currency: repo.currency, hours: 0)
      client.currentHourlyRate = (client.currentHourlyRate ?? 0) + repo.hourlyRate
      clients[key] = client
    }
    let sorted = clients.values.sorted {
      let leftActive = ($0.currentHourlyRate ?? 0) > 0
      let rightActive = ($1.currentHourlyRate ?? 0) > 0
      if leftActive != rightActive {
        return leftActive
      }
      if $0.hours != $1.hours {
        return $0.hours > $1.hours
      }
      return ($0.name, $0.currency) < ($1.name, $1.currency)
    }
    return Array(sorted.prefix(Earnings.maxDetailRows))
  }

  static func repos(_ summary: NjunisSummary, billed: [BilledRow]) -> [Earnings.Repo] {
    var amounts: [String: [String: Double]] = [:]
    for row in billed {
      amounts[row.repo, default: [:]][row.currency, default: 0] += row.amount
    }
    // The summary already merges duplicate basenames and orders them by union time.
    return summary.breakdown.prefix(Earnings.maxDetailRows).map { row in
      Earnings.Repo(name: row.label, hours: row.unionMs / 3_600_000, amounts: amounts[row.label] ?? [:])
    }
  }
}
