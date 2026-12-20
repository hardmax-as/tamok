import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// The rules that turn njunis's `/status` and `/roi` into `Earnings`, and where njunis lives.
@Suite(.timeLimit(.minutes(5)))
struct EarningsCalculatorTests {
  // MARK: Shape

  @Test func fixturesWithTheVerifiedShapeDecode() throws {
    let month = try NjunisFixture.roi("roi-month")
    #expect(month.rows.count == 5)
    #expect(month.rows.first { $0.repoName == "notes" }?.billedAmount == nil)
    let status = try NjunisFixture.status()
    #expect(status.activeSessions.count == 5)
    #expect(status.generatedAt == 1_795_795_200_000)
  }

  /// docs/CLAUDE.md: a parser must fail loudly when a field it needs disappears.
  @Test func aMissingRequiredFieldFailsDecoding() throws {
    let text = try Fixture.text("synthetic/njunis/roi-today.json")
    let renamed = Data(text.replacingOccurrences(of: "\"unionMs\"", with: "\"unionMillis\"").utf8)
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(NjunisRoi.self, from: renamed) }
    let status = try Fixture.text("synthetic/njunis/status.json")
    let noActivity = Data(status.replacingOccurrences(of: "\"lastActivityTs\"", with: "\"lastTs\"").utf8)
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(NjunisStatus.self, from: noActivity) }
  }

  @Test func legacyHealthOmitsVersionButWrongTypesFail() throws {
    let decoder = JSONDecoder()
    #expect(try decoder.decode(NjunisHealth.self, from: Data(#"{"version":"2.0"}"#.utf8)).apiVersion == 1)
    for body in [#"{"apiVersion":null}"#, #"{"apiVersion":"1"}"#] {
      #expect(throws: DecodingError.self) { try decoder.decode(NjunisHealth.self, from: Data(body.utf8)) }
    }
  }

  @Test func requiredReportKeysMustBePresentEvenWhenNullable() throws {
    let decoder = JSONDecoder()
    let roi = try Fixture.text("synthetic/njunis/roi-week.json")
    for key in ["clientName", "billedAmount", "billedCurrency"] {
      let changed = roi.replacingOccurrences(of: key, with: "renamed")
      #expect(throws: DecodingError.self) { try decoder.decode(NjunisRoi.self, from: Data(changed.utf8)) }
    }
    let summary = try Fixture.text("real/njunis/summary-today.json")
    for key in ["totalMs", "breakdown", "label", "unionMs"] {
      let changed = summary.replacingOccurrences(of: key, with: "renamed")
      #expect(throws: DecodingError.self) { try decoder.decode(NjunisSummary.self, from: Data(changed.utf8)) }
    }
  }

  @Test func largeReportsCapDetailsAfterCombiningEachCurrency() {
    let rows = (0 ..< 100).map {
      NjunisRoi.Row(
        repoName: "repo-\($0)",
        unionMs: 3_600_000,
        billedAmount: 10,
        billedCurrency: "USD",
        clientName: "Client \($0)"
      )
    }
    let extra = NjunisRoi.Row(
      repoName: "repo-0",
      unionMs: 3_600_000,
      billedAmount: 200,
      billedCurrency: "NOK",
      clientName: "Client 0"
    )
    let billed = EarningsCalculator.billed(.init(rows: rows + [rows[0], extra]))
    let clients = EarningsCalculator.clients(billed)
    #expect(clients.count == Earnings.maxDetailRows)
    #expect(clients.first == .init(name: "Client 0", amount: 20, currency: "USD", hours: 2))
    let summary = NjunisSummary(totalMs: 367_200_000, breakdown: rows.map { .init(label: $0.repoName, unionMs: 1) })
    let repos = EarningsCalculator.repos(summary, billed: billed)
    #expect(repos.count == Earnings.maxDetailRows)
    #expect(repos.first?.amounts == ["USD": 20, "NOK": 200])
  }

  // MARK: Calculator

  @Test func computesAmountsAndTheLiveRateFromFixtures() throws {
    let earnings = try #require(EarningsCalculator.compute(
      month: NjunisFixture.roi("roi-month"),
      week: NjunisFixture.roi("roi-week"),
      today: NjunisFixture.roi("roi-today"),
      status: NjunisFixture.status(),
      asOf: NjunisFixture.now
    ))
    #expect(earnings.currency == "NOK")
    #expect(earnings.todayAmount == 2350)
    #expect(earnings.weekAmount == 5950)
    #expect(earnings.monthAmount == 20650)
    // example-app (two agents, counted once) 1250 + side-project 950. example-api is idle for > 5 min;
    // notes is active but not billable.
    #expect(earnings.currentHourlyRate == 2200)
    #expect(earnings.activeRepoCount == 2)
    #expect(earnings.activeRepos == [
      .init(name: "example-app", clientName: "Example Client", currency: "NOK", hourlyRate: 1250),
      .init(name: "side-project", clientName: "Other Client", currency: "NOK", hourlyRate: 950),
    ])
    #expect(earnings.perClient?.map(\.currentHourlyRate) == [1250, 950])
    #expect(earnings.daemonReachable)
    #expect(earnings.asOf == NjunisFixture.now)
  }

  @Test func theActiveWindowIsFiveMinutesFromTheDaemonsClock() throws {
    let at = 1_795_795_200_000.0
    let status = NjunisStatus(generatedAt: at, activeSessions: [
      .init(repoName: "example-api", lastActivityTs: at - 299_000),
      .init(repoName: "side-project", lastActivityTs: at - 300_000),
    ])
    let earnings = try #require(EarningsCalculator.compute(
      month: NjunisFixture.roi("roi-month"),
      week: NjunisFixture.roi("roi-week"),
      today: NjunisFixture.roi("roi-today"),
      status: status,
      asOf: Date(timeIntervalSince1970: 0)
    ))
    #expect(earnings.currentHourlyRate == 1250)
    #expect(earnings.activeRepoCount == 1)
  }

  @Test func rowsSharingARepoNameGiveTheirCombinedRate() throws {
    let month = NjunisRoi(rows: [
      .init(repoName: "app", unionMs: 3_600_000, billedAmount: 1000, billedCurrency: "NOK", clientName: "A"),
      .init(repoName: "app", unionMs: 3_600_000, billedAmount: 2000, billedCurrency: "NOK", clientName: "B"),
    ])
    let status = NjunisStatus(
      generatedAt: 10_000_000,
      activeSessions: [.init(repoName: "app", lastActivityTs: 9_999_000)]
    )
    let earnings = try #require(EarningsCalculator.compute(
      month: month, week: month, today: month, status: status, asOf: NjunisFixture.now
    ))
    #expect(earnings.currentHourlyRate == 1500)
    #expect(earnings.activeRepoCount == 1)
    #expect(earnings.activeRepos?.first?.clientName == nil)
    #expect(earnings.perClient?.allSatisfy { $0.currentHourlyRate == nil } == true)
  }

  @Test func picksTheLargestCurrencyAndIgnoresJunk() throws {
    let month = NjunisRoi(rows: [
      .init(repoName: "a", unionMs: 3_600_000, billedAmount: 100, billedCurrency: "NOK"),
      .init(repoName: "b", unionMs: 3_600_000, billedAmount: 900, billedCurrency: "USD"),
      .init(repoName: "c", unionMs: 3_600_000, billedAmount: -5, billedCurrency: "USD"),
      .init(repoName: "d", unionMs: 3_600_000, billedAmount: .infinity, billedCurrency: "USD"),
      .init(repoName: "e", unionMs: 3_600_000, billedAmount: 50, billedCurrency: nil),
    ])
    let idle = NjunisStatus(generatedAt: 0, activeSessions: [])
    let earnings = try #require(EarningsCalculator.compute(
      month: month, week: month, today: month, status: idle, asOf: NjunisFixture.now
    ))
    #expect(earnings.currency == "USD")
    #expect(earnings.monthAmount == 900)
    #expect(earnings.currentHourlyRate == 0)
  }

  @Test func withNothingBilledItKeepsThePreviousCurrencyOrStaysHidden() {
    let empty = NjunisRoi(rows: [])
    let idle = NjunisStatus(generatedAt: 0, activeSessions: [])
    #expect(EarningsCalculator.compute(
      month: empty,
      week: empty,
      today: empty,
      status: idle,
      asOf: NjunisFixture.now
    ) == nil)
    let kept = EarningsCalculator.compute(
      month: empty, week: empty, today: empty, status: idle, previousCurrency: "NOK", asOf: NjunisFixture.now
    )
    #expect(kept?.currency == "NOK")
    #expect(kept?.monthAmount == 0)
  }

  @Test func windowsAreLocalMidnightMondayAndTheFirst() {
    let windows = EarningsWindows.starting(at: NjunisFixture.now, calendar: NjunisFixture.utc)
    #expect(windows.today == Date(timeIntervalSince1970: 1_795_737_600)) // 2026-11-27T00:00Z
    #expect(windows.week == Date(timeIntervalSince1970: 1_795_392_000)) // Monday 2026-11-23T00:00Z
    #expect(windows.month == Date(timeIntervalSince1970: 1_793_491_200)) // 2026-11-01T00:00Z
    let oslo = EarningsWindows.calendar(timeZone: TimeZone(identifier: "Europe/Oslo") ?? .gmt)
    // 23:30 UTC on Friday is already Saturday in Oslo.
    let late = Date(timeIntervalSince1970: 1_795_822_200)
    #expect(EarningsWindows.starting(at: late, calendar: oslo).today == Date(timeIntervalSince1970: 1_795_820_400))
  }

  // MARK: Location

  @Test func locationFollowsNjunissOwnOverrides() throws {
    let dir = try TempDirectory()
    defer { dir.cleanup() }
    let config = try dir.write("config.yaml", "locale: nb\ndaemonPort: 41999\n")
    let plain = NjunisLocation.resolve(environment: ["HOME": dir.url.path])
    #expect(plain.baseURL.absoluteString == "http://127.0.0.1:41920")
    #expect(plain.tokenPath == dir.url.appending(path: ".ait/daemon-token").path)
    let fromConfig = NjunisLocation.resolve(environment: [
      "HOME": dir.url.path, "AIT_CONFIG_PATH": config.path, "AIT_TOKEN_PATH": "/tmp/token",
    ])
    #expect(fromConfig.baseURL.absoluteString == "http://127.0.0.1:41999")
    #expect(fromConfig.tokenPath == "/tmp/token")
    let fromPort = NjunisLocation.resolve(environment: ["HOME": dir.url.path, "AIT_DAEMON_PORT": "41930"])
    #expect(fromPort.baseURL.absoluteString == "http://127.0.0.1:41930")
  }

  /// Njunis API contract v1: data home `~/.njunis`, `~/.ait` only on machines
  /// never migrated; `NJUNIS_*` env wins over the legacy `AIT_*` names.
  @Test func locationPrefersTheNjunisDataHome() throws {
    let dir = try TempDirectory()
    defer { dir.cleanup() }
    _ = try dir.write(".njunis/config.yaml", "daemonPort: 41950\n")
    let migrated = NjunisLocation.resolve(environment: ["HOME": dir.url.path])
    #expect(migrated.tokenPath == dir.url.appending(path: ".njunis/daemon-token").path)
    #expect(migrated.baseURL.absoluteString == "http://127.0.0.1:41950")
    let fromEnv = NjunisLocation.resolve(environment: [
      "HOME": dir.url.path, "NJUNIS_TOKEN_PATH": "/tmp/njunis-token", "AIT_TOKEN_PATH": "/tmp/ait-token",
      "NJUNIS_DAEMON_PORT": "41960", "AIT_DAEMON_PORT": "41930",
    ])
    #expect(fromEnv.tokenPath == "/tmp/njunis-token")
    #expect(fromEnv.baseURL.absoluteString == "http://127.0.0.1:41960")
  }

  @Test func tokenFileIsTrimmedAndBoundedAndNeverEmpty() throws {
    let dir = try TempDirectory()
    defer { dir.cleanup() }
    let good = try dir.write("token", "abc123\n")
    #expect(NjunisClient.tokenFromFile(good.path) == "abc123")
    let empty = try dir.write("empty", "\n")
    #expect(NjunisClient.tokenFromFile(empty.path) == nil)
    let huge = try dir.write("huge", String(repeating: "x", count: 5000))
    #expect(NjunisClient.tokenFromFile(huge.path) == nil)
    #expect(NjunisClient.tokenFromFile(dir.url.appending(path: "missing").path) == nil)
  }
}
