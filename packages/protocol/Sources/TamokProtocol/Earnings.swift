import Foundation

// MARK: - Integrations

/// Money earned, read by the host from Njunis (docs/STACK.md "Integration: Njunis earnings").
/// The host sums the daemon's billed amounts by currency. The app extrapolates `todayAmount` with
/// `currentHourlyRate` between frames while agents work.
public struct Earnings: Codable, Equatable, Hashable, Sendable {
  /// ISO 4217 code of the headline totals, for example "NOK".
  public var currency: String
  /// Billed since local midnight on the host.
  public var todayAmount: Double
  /// Billed since the start of the host's local week (Monday).
  public var weekAmount: Double
  /// Billed since the first of the host's local month.
  public var monthAmount: Double
  /// Per hour, right now: the sum of the hourly rates of repos with agent activity in the last 5 minutes,
  /// each repo counted once. 0 when no agent works on a billable repo.
  public var currentHourlyRate: Double
  /// How many repos contribute to `currentHourlyRate`.
  public var activeRepoCount: Int
  /// Timestamp of the live day read. Week and month use cached reports.
  public var asOf: Date
  /// False once Njunis has failed to answer several polls in a row; the amounts are then the last
  /// known ones and `currentHourlyRate` is 0.
  public var daemonReachable: Bool

  /// Optional so a current phone can still read a totals-only frame.
  public var perClient: [Client]?
  public var hoursToday: Double?
  public var hoursWeek: Double?
  public var perRepo: Repositories?
  public var activeRepos: [ActiveRepo]?
  /// Missing from older hosts, whose week and month amounts are always known.
  public var unavailablePeriods: [Period]?

  public enum Period: String, Codable, Sendable { case week, month }

  public struct ActiveRepo: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var clientName: String?
    public var currency: String
    public var hourlyRate: Double

    public init(name: String, clientName: String?, currency: String, hourlyRate: Double) {
      self.name = name
      self.clientName = clientName
      self.currency = currency
      self.hourlyRate = hourlyRate
    }
  }

  public static let maxDetailRows = 32

  public struct Client: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var amount: Double
    public var currency: String
    public var hours: Double

    public var currentHourlyRate: Double?

    public init(name: String, amount: Double, currency: String, hours: Double, currentHourlyRate: Double? = nil) {
      self.currentHourlyRate = currentHourlyRate
      self.name = name
      self.amount = amount
      self.currency = currency
      self.hours = hours
    }
  }

  public struct Repo: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var hours: Double
    /// ROI can return several currencies for the same repo display name.
    public var amounts: [String: Double]

    public init(name: String, hours: Double, amounts: [String: Double]) {
      self.name = name
      self.hours = hours
      self.amounts = amounts
    }
  }

  public struct Repositories: Codable, Equatable, Hashable, Sendable {
    public var today: [Repo]
    public var week: [Repo]

    public init(today: [Repo], week: [Repo]) {
      self.today = today
      self.week = week
    }
  }

  public init(
    currency: String,
    todayAmount: Double,
    weekAmount: Double,
    monthAmount: Double,
    currentHourlyRate: Double,
    activeRepoCount: Int,
    asOf: Date,
    daemonReachable: Bool,
    perClient: [Client]? = nil,
    hoursToday: Double? = nil,
    hoursWeek: Double? = nil,
    perRepo: Repositories? = nil,
    activeRepos: [ActiveRepo]? = nil,
    unavailablePeriods: [Period]? = nil
  ) {
    self.currency = currency
    self.todayAmount = todayAmount
    self.weekAmount = weekAmount
    self.monthAmount = monthAmount
    self.currentHourlyRate = currentHourlyRate
    self.activeRepoCount = activeRepoCount
    self.asOf = asOf
    self.daemonReachable = daemonReachable
    self.perClient = perClient
    self.hoursToday = hoursToday
    self.hoursWeek = hoursWeek
    self.perRepo = perRepo
    self.activeRepos = activeRepos
    self.unavailablePeriods = unavailablePeriods
  }
}

public extension Earnings {
  /// Bound both the host's outgoing detail and what a phone accepts from a paired host.
  mutating func limitDetails() {
    hoursToday = hoursToday.flatMap(Self.validHours)
    hoursWeek = hoursWeek.flatMap(Self.validHours)
    perClient = perClient.map { clients in
      clients.prefix(Self.maxDetailRows).compactMap { client in
        guard Self.validHours(client.hours) != nil, Self.validAmount(client.amount),
              Self.validCurrency(client.currency) else { return nil }
        var copy = client
        copy.name = Self.displayName(copy.name)
        copy.currentHourlyRate = copy.currentHourlyRate.flatMap { (0 ... 1_000_000).contains($0) ? $0 : nil }
        return copy
      }
    }
    activeRepos = activeRepos.map { repos in
      repos.prefix(Self.maxDetailRows).compactMap { repo in
        guard (0 ... 1_000_000).contains(repo.hourlyRate), Self.validCurrency(repo.currency) else { return nil }
        return ActiveRepo(
          name: Self.displayName(repo.name),
          clientName: repo.clientName.map(Self.displayName),
          currency: repo.currency,
          hourlyRate: repo.hourlyRate
        )
      }
    }
    if let repos = perRepo {
      perRepo = Repositories(today: Self.limited(repos.today), week: Self.limited(repos.week))
    }
  }

  private static func limited(_ rows: [Repo]) -> [Repo] {
    rows.prefix(maxDetailRows).compactMap { repo in
      guard validHours(repo.hours) != nil else { return nil }
      let currencies = repo.amounts.keys.filter(validCurrency).sorted().prefix(8)
      var amounts: [String: Double] = [:]
      for currency in currencies {
        if let amount = repo.amounts[currency], validAmount(amount) {
          amounts[currency] = amount
        }
      }
      return Repo(name: displayName(repo.name), hours: repo.hours, amounts: amounts)
    }
  }

  private static func validHours(_ hours: Double) -> Double? {
    (0 ... 1_000_000_000).contains(hours) ? hours : nil
  }

  private static func validAmount(_ amount: Double) -> Bool {
    (0 ... 1_000_000_000_000).contains(amount)
  }

  private static func validCurrency(_ currency: String) -> Bool {
    (3 ... 8).contains(currency.utf8.count) && currency.allSatisfy { $0.isASCII && $0.isLetter }
  }

  private static func displayName(_ name: String) -> String {
    PushPreviewContent.cap(name, characters: 80, bytes: 240)
  }
}
