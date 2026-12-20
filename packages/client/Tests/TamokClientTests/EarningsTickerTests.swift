import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct EarningsTickerTests {
  static let utc = EarningsTicker.calendar(timeZone: TimeZone(identifier: "UTC") ?? .gmt)
  /// 2026-11-27T16:00:00Z, a Friday.
  static let noon = Date(timeIntervalSince1970: 1_795_795_200)

  func earnings(
    today: Double = 1000,
    week: Double = 5000,
    month: Double = 20000,
    rate: Double = 3600,
    asOf: Date = noon,
    reachable: Bool = true
  ) -> Earnings {
    Earnings(
      currency: "NOK", todayAmount: today, weekAmount: week, monthAmount: month,
      currentHourlyRate: rate, activeRepoCount: rate > 0 ? 2 : 0, asOf: asOf, daemonReachable: reachable
    )
  }

  func read(_ ticker: inout EarningsTicker, at date: Date) throws -> EarningsTicker.Reading {
    let reading = ticker.reading(at: date)
    return try #require(reading)
  }

  @Test func nothingBeforeTheFirstFrame() {
    var ticker = EarningsTicker(calendar: Self.utc)
    #expect(ticker.reading(at: Self.noon) == nil)
  }

  @Test func ticksEverySecondAtTheHourlyRate() throws {
    var ticker = EarningsTicker(calendar: Self.utc)
    ticker.update(earnings(), receivedAt: Self.noon)
    let start = try read(&ticker, at: Self.noon)
    #expect(start.today == 1000)
    #expect(start.isTicking)
    // 3600 per hour is 1 per second.
    let later = try read(&ticker, at: Self.noon.addingTimeInterval(10))
    #expect(abs(later.today - 1010) < 1e-9)
    #expect(abs(later.week - 5010) < 1e-9)
    #expect(abs(later.month - 20010) < 1e-9)
  }

  @Test func neverGoesBackwardsWhenAFrameIsLower() throws {
    var ticker = EarningsTicker(calendar: Self.utc)
    ticker.update(earnings(), receivedAt: Self.noon)
    let shown = try read(&ticker, at: Self.noon.addingTimeInterval(15)).today // 1015
    // Njunis had only booked 1005 by then: hold until the new extrapolation passes what is shown.
    let resync = Self.noon.addingTimeInterval(15)
    ticker.update(earnings(today: 1005, asOf: resync), receivedAt: resync)
    var previous = shown
    for second in 0 ... 20 {
      let value = try read(&ticker, at: resync.addingTimeInterval(Double(second))).today
      #expect(value >= previous, "went backwards at +\(second) s")
      previous = value
    }
    #expect(abs(previous - 1025) < 1e-9) // caught up: 1005 + 20
  }

  @Test func aHigherFrameJumpsUp() throws {
    var ticker = EarningsTicker(calendar: Self.utc)
    ticker.update(earnings(), receivedAt: Self.noon)
    _ = ticker.reading(at: Self.noon.addingTimeInterval(15))
    let resync = Self.noon.addingTimeInterval(15)
    ticker.update(earnings(today: 1100, asOf: resync), receivedAt: resync)
    let jumped = try read(&ticker, at: resync)
    #expect(jumped.today == 1100)
  }

  @Test func midnightResetsTodayButNotTheWeekOrMonth() throws {
    var ticker = EarningsTicker(calendar: Self.utc)
    let lateFriday = Date(timeIntervalSince1970: 1_795_823_990) // 2026-11-27T23:59:50Z
    ticker.update(earnings(asOf: lateFriday), receivedAt: lateFriday)
    let beforeMidnight = try read(&ticker, at: lateFriday.addingTimeInterval(5))
    #expect(beforeMidnight.today == 1005)
    // 10 s after midnight, before the next frame: only the time since midnight counts for today.
    let reading = try read(&ticker, at: lateFriday.addingTimeInterval(20))
    #expect(abs(reading.today - 10) < 1e-9)
    #expect(abs(reading.week - 5020) < 1e-9)
    let shown = try read(&ticker, at: lateFriday.addingTimeInterval(29))
    #expect(abs(shown.today - 19) < 1e-9)
    // The host's first frame of the new day says 15: hold 19 until 15 + rate × elapsed passes it.
    let saturday = lateFriday.addingTimeInterval(30)
    ticker.update(earnings(today: 15, week: 5025, asOf: saturday), receivedAt: saturday)
    let held = try read(&ticker, at: saturday)
    #expect(abs(held.today - 19) < 1e-9)
    let caughtUp = try read(&ticker, at: saturday.addingTimeInterval(10))
    #expect(abs(caughtUp.today - 25) < 1e-9)
  }

  @Test func mondayResetsTheWeekAndTheFirstResetsTheMonth() throws {
    let sunday = Date(timeIntervalSince1970: 1_795_996_790) // Sunday 2026-11-29T23:59:50Z
    var ticker = EarningsTicker(calendar: Self.utc)
    ticker.update(earnings(asOf: sunday), receivedAt: sunday)
    let monday = try read(&ticker, at: sunday.addingTimeInterval(20))
    #expect(abs(monday.week - 10) < 1e-9)
    #expect(abs(monday.month - 20020) < 1e-9) // still November

    let lastOfMonth = Date(timeIntervalSince1970: 1_796_083_190) // Monday 2026-11-30T23:59:50Z
    var monthTicker = EarningsTicker(calendar: Self.utc)
    monthTicker.update(earnings(asOf: lastOfMonth), receivedAt: lastOfMonth)
    let december = try read(&monthTicker, at: lastOfMonth.addingTimeInterval(20))
    #expect(abs(december.month - 10) < 1e-9)
    #expect(abs(december.week - 5020) < 1e-9) // Tuesday 1 December is the same week
  }

  @Test func stopsAfterTheExtrapolationLimit() throws {
    var ticker = EarningsTicker(calendar: Self.utc)
    ticker.update(earnings(), receivedAt: Self.noon)
    let limit = EarningsTicker.maxExtrapolation
    let atLimit = try read(&ticker, at: Self.noon.addingTimeInterval(limit))
    let wayLater = try read(&ticker, at: Self.noon.addingTimeInterval(limit * 10))
    #expect(atLimit.today == wayLater.today)
    #expect(!wayLater.isTicking)
  }

  @Test func doesNotTickWhenTheDaemonIsUnreachableOrIdle() throws {
    var ticker = EarningsTicker(calendar: Self.utc)
    ticker.update(earnings(reachable: false), receivedAt: Self.noon)
    let unreachable = try read(&ticker, at: Self.noon.addingTimeInterval(30))
    #expect(unreachable.today == 1000)
    #expect(!unreachable.isTicking)
    #expect(!unreachable.daemonReachable)
    ticker.update(earnings(rate: 0), receivedAt: Self.noon)
    let idle = try read(&ticker, at: Self.noon.addingTimeInterval(30))
    #expect(idle.today == 1000)
  }

  @Test func unsupportedVersionReplacesFiguresAndRecovers() {
    let store = HostStore()
    let value = earnings()
    store.apply(.earnings(value), at: value.asOf)
    store.apply(.earningsUnsupported(apiVersion: 2), at: value.asOf)
    #expect(store.earnings == nil)
    #expect(store.unsupportedEarningsVersion == 2)
    #expect(store.earningsReceivedAt == value.asOf)
    store.apply(.earnings(value), at: value.asOf)
    #expect(store.unsupportedEarningsVersion == nil)
    #expect(store.earnings == value)
    store.apply(.earningsUnsupported(apiVersion: 3), at: value.asOf)
    store.reset()
    #expect(store.unsupportedEarningsVersion == nil && store.earningsReceivedAt == nil)
  }

  @Test func sanitizerDropsGarbage() {
    #expect(EarningsSanitizer.sanitized(earnings(today: .nan)) == nil)
    #expect(EarningsSanitizer.sanitized(earnings(week: -1)) == nil)
    var bad = earnings()
    bad.currency = "<script>"
    #expect(EarningsSanitizer.sanitized(bad) == nil)
    #expect(EarningsSanitizer.sanitized(earnings(rate: .infinity))?.currentHourlyRate == 0)
    var lower = earnings()
    lower.currency = "nok"
    #expect(EarningsSanitizer.sanitized(lower)?.currency == "NOK")
  }
}

@Suite(.timeLimit(.minutes(5)))
struct EarningsInStoreTests {
  @Test func storeKeepsTheLatestValidFrameAndForgetsOnReset() {
    let store = HostStore()
    #expect(store.earnings == nil)
    let value = DemoEarnings(started: EarningsTickerTests.noon).value(at: EarningsTickerTests.noon)
    store.apply(.earnings(value), at: EarningsTickerTests.noon)
    #expect(store.earnings == value)
    #expect(store.earningsReceivedAt == EarningsTickerTests.noon)
    var junk = value
    junk.todayAmount = .nan
    store.apply(.earnings(junk))
    #expect(store.earnings == value)
    store.reset()
    #expect(store.earnings == nil)
  }

  @Test func demoHostSendsEarningsAfterTheSnapshotAndKeepsTicking() async {
    let store = HostStore()
    let host = DemoHost(stepDelay: .milliseconds(20), earningsInterval: .milliseconds(50))
    let connection = HostConnection(
      store: store, deviceId: "demo", configuration: Fixtures.fast, makeTransport: host.transportFactory()
    )
    await connection.start()
    #expect(await eventually { store.earnings != nil && !store.sessions.isEmpty })
    let first = store.earnings?.todayAmount ?? 0
    #expect(store.earnings?.currentHourlyRate == DemoEarnings.hourlyRate)
    #expect(await eventually { (store.earnings?.todayAmount ?? 0) > first })
    await connection.stop()
  }

  /// An app older than a frame kind gets `.undecodableFrame` from its transport; it must skip the frame
  /// and stay live, never reconnect or fail.
  @Test func undecodableFramesAreSkipped() async throws {
    let factory = FakeHostFactory { _, _ in .snapshot(seq: 1, sessions: [Fixtures.session("a", .working)]) }
    let store = HostStore()
    let connection = HostConnection(store: store, deviceId: "device-1", configuration: Fixtures.fast) {
      factory.make()
    }
    await connection.start()
    #expect(await eventually { store.connection == .live })
    let transport = try #require(factory.all.first)
    await transport.fail(.undecodableFrame)
    await transport.fail(.frameTooLarge)
    await transport.deliver(.sessionUpdated(seq: 2, session: Fixtures.session("a", .done)))
    #expect(await eventually { store.sessions["a"]?.state == .done })
    #expect(store.connection == .live)
    #expect(factory.all.count == 1)
    await connection.stop()
  }
}

@Suite(.timeLimit(.minutes(5)))
struct EarningsFormatTests {
  /// nb_NO groups with a no-break space (U+00A0 or U+202F depending on the ICU version).
  func plain(_ text: String) -> String {
    text.replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ")
  }

  @Test func norwegianNumberStyleWithKroner() {
    #expect(plain(EarningsFormat.amount(3412.559, currency: "NOK", fractionDigits: 2)) == "3 412,55 kr")
    #expect(plain(EarningsFormat.amount(18950.99, currency: "NOK")) == "18 950 kr")
    #expect(plain(EarningsFormat.rate(2200, currency: "NOK")) == "+2 200 kr/t")
    #expect(plain(EarningsFormat.amount(1500, currency: "USD")) == "1 500 USD")
    #expect(plain(EarningsFormat.rate(80, currency: "EUR")) == "+80 EUR/h")
  }
}
