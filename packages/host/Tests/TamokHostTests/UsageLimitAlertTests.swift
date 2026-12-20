import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// TAM-45: a push at 80 % and 95 % of a window and when a window that reached 95 % resets; never at
/// startup for a level already passed, never twice for one level in one window period.
@Suite(.timeLimit(.minutes(5)))
struct UsageLimitAlertTests {
  static let start = Date(timeIntervalSince1970: 1_800_000_000)
  static let reset = start.addingTimeInterval(3 * 86400)

  static func window(_ percent: Double?, resets: Date? = reset, id: String = "codex:codex:primary") -> UsageWindow {
    UsageWindow(id: id, agent: "codex", windowMinutes: 10080, percentUsed: percent, resetsAt: resets, plan: "pro")
  }

  @Test func theFirstReadingIsABaseline() {
    var alerts = UsageLimitAlerts()
    #expect(alerts.evaluate([Self.window(97)], now: Self.start).isEmpty)
    #expect(alerts.evaluate([Self.window(98)], now: Self.start.addingTimeInterval(60)).isEmpty)
  }

  @Test func historicalClaudeObservationDoesNotTriggerAThresholdPush() {
    var alerts = UsageLimitAlerts()
    _ = alerts.evaluate([], now: Self.start)
    var window = Self.window(nil, id: "claude:weekly_all")
    window.lastKnownPercent = 97
    window.agent = "claude"
    window.capturedAt = Self.start - 7200
    #expect(alerts.evaluate([window], now: Self.start).isEmpty)
  }

  @Test func crossingEightyThenNinetyFivePushesOnceEach() {
    var alerts = UsageLimitAlerts()
    _ = alerts.evaluate([Self.window(70)], now: Self.start)
    #expect(alerts.evaluate([Self.window(81)], now: Self.start.addingTimeInterval(60)).map(\.kind) == [.reached(80)])
    #expect(alerts.evaluate([Self.window(85)], now: Self.start.addingTimeInterval(120)).isEmpty)
    #expect(alerts.evaluate([Self.window(96)], now: Self.start.addingTimeInterval(180)).map(\.kind) == [.reached(95)])
    #expect(alerts.evaluate([Self.window(99)], now: Self.start.addingTimeInterval(240)).isEmpty)
  }

  @Test func jumpingPastBothLevelsSendsOnlyTheHigher() {
    var alerts = UsageLimitAlerts()
    _ = alerts.evaluate([Self.window(50)], now: Self.start)
    #expect(alerts.evaluate([Self.window(97)], now: Self.start.addingTimeInterval(60)).map(\.kind) == [.reached(95)])
  }

  @Test func aCappedWindowPushesWhenItResets() {
    var alerts = UsageLimitAlerts()
    _ = alerts.evaluate([Self.window(90)], now: Self.start)
    _ = alerts.evaluate([Self.window(100)], now: Self.start.addingTimeInterval(60))
    // The reset time passes; the source now says unknown (the old number is about the old window).
    let after = Self.reset.addingTimeInterval(30)
    let sent = alerts.evaluate([Self.window(nil, resets: nil)], now: after)
    #expect(sent.map(\.kind) == [.reset])
    #expect(sent.first?.window.id == "codex:codex:primary")
    #expect(alerts.evaluate([Self.window(nil, resets: nil)], now: after.addingTimeInterval(60)).isEmpty)
  }

  @Test func aWindowBelowNinetyFiveResetsQuietly() {
    var alerts = UsageLimitAlerts()
    _ = alerts.evaluate([Self.window(60)], now: Self.start)
    #expect(alerts.evaluate([Self.window(nil, resets: nil)], now: Self.reset.addingTimeInterval(1)).isEmpty)
  }

  @Test func aNewPeriodArmsTheLevelsAgain() {
    var alerts = UsageLimitAlerts()
    _ = alerts.evaluate([Self.window(70)], now: Self.start)
    _ = alerts.evaluate([Self.window(85)], now: Self.start.addingTimeInterval(60))
    let next = Self.reset.addingTimeInterval(7 * 86400)
    let later = Self.reset.addingTimeInterval(3600)
    _ = alerts.evaluate([Self.window(10, resets: next)], now: later)
    #expect(alerts.evaluate([Self.window(82, resets: next)], now: later.addingTimeInterval(60)).map(\.kind) == [
      .reached(80),
    ])
  }

  @Test func aFlappingSourceIsRateLimited() {
    var alerts = UsageLimitAlerts()
    let ids = (0 ..< 10).map { "claude:kind\($0)" }
    _ = alerts.evaluate(ids.map { Self.window(10, id: $0) }, now: Self.start)
    let sent = alerts.evaluate(ids.map { Self.window(90, id: $0) }, now: Self.start.addingTimeInterval(60))
    #expect(sent.count == UsageLimitAlerts.maxPerHour)
  }
}
