import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// TAM-49: the day's figures from status transitions only. Times are in Europe/Oslo so "today" is
/// local midnight, as for the earnings windows.
@Suite(.timeLimit(.minutes(5)))
struct TodayLedgerTests {
  static let calendar = EarningsWindows.calendar(timeZone: TimeZone(identifier: "Europe/Oslo") ?? .current)
  /// 2026-11-28 00:00 in Oslo (23:00 UTC the day before).
  static let midnight = Date(timeIntervalSince1970: 1_795_820_400)
  static let nine = midnight.addingTimeInterval(9 * 3600)

  static func at(_ minutes: Double) -> Date {
    nine.addingTimeInterval(minutes * 60)
  }

  static func ledger() -> TodayLedger {
    TodayLedger(dayStart: calendar.startOfDay(for: nine))
  }

  @Test func dayStartIsLocalMidnight() {
    #expect(Self.ledger().dayStart == Self.midnight)
  }

  @Test func parallelAgentsCountOnce() {
    var ledger = Self.ledger()
    // A works 9:00–9:30, B works 9:10–9:50: the union is 50 minutes, not 70.
    ledger.observe("a", .working, at: Self.at(0), calendar: Self.calendar)
    ledger.observe("b", .working, at: Self.at(10), calendar: Self.calendar)
    ledger.observe("a", .idle, at: Self.at(30), calendar: Self.calendar)
    ledger.observe("b", .idle, at: Self.at(50), calendar: Self.calendar)
    let stats = ledger.stats(at: Self.at(60))
    #expect(stats.agentSeconds == 50 * 60)
    #expect(stats.agentHoursSeconds == 4200.0)
    #expect(stats.agentCount == 2)
    #expect(stats.sessionsActive == 2)
    #expect(stats.workingNow == 0)
  }

  @Test func openWorkCountsUpToNow() {
    var ledger = Self.ledger()
    ledger.observe("a", .working, at: Self.at(0), calendar: Self.calendar)
    ledger.observe("a", .working, at: Self.at(5), calendar: Self.calendar) // repeated update: no restart
    let stats = ledger.stats(at: Self.at(20))
    #expect(stats.agentSeconds == 20 * 60)
    #expect(stats.workingNow == 1)
  }

  @Test func neededYouCountsEntriesAndTheMedianAnswerIsToTheNextWorkingOrIdle() {
    var ledger = Self.ledger()
    let c = Self.calendar
    // Three waits, answered after 60 s (→ working), 300 s (→ idle) and 120 s (→ working).
    ledger.observe("a", .needsYou(reason: .permission), at: Self.at(0), calendar: c)
    ledger.observe("a", .needsYou(reason: .question), at: Self.at(0.5), calendar: c) // still the same wait
    ledger.observe("a", .working, at: Self.at(1), calendar: c)
    ledger.observe("b", .needsYou(reason: .input), at: Self.at(10), calendar: c)
    ledger.observe("b", .idle, at: Self.at(15), calendar: c)
    ledger.observe("a", .needsYou(reason: .permission), at: Self.at(20), calendar: c)
    ledger.observe("a", .working, at: Self.at(22), calendar: c)
    // A wait that ends in failure is not an answer.
    ledger.observe("c", .needsYou(reason: .permission), at: Self.at(30), calendar: c)
    ledger.observe("c", .failed, at: Self.at(31), calendar: c)
    let stats = ledger.stats(at: Self.at(40))
    #expect(stats.neededYou == 4)
    #expect(stats.answerCount == 3)
    #expect(stats.medianAnswerSeconds == 120)
    #expect(stats.waits?.compactMap(\.answerSeconds) == [120, 300, 60])
    #expect(stats.waits?.first?.pending == false)
    #expect(stats.waits?.first?.answerSeconds == nil)
    #expect(stats.sessionsActive == 3)
  }

  @Test func theMedianOfAnEvenCountIsTheMeanOfTheMiddleTwo() {
    var ledger = Self.ledger()
    let c = Self.calendar
    ledger.observe("a", .needsYou(reason: .permission), at: Self.at(0), calendar: c)
    ledger.observe("a", .working, at: Self.at(1), calendar: c)
    ledger.observe("a", .needsYou(reason: .permission), at: Self.at(10), calendar: c)
    ledger.observe("a", .idle, at: Self.at(13), calendar: c)
    #expect(ledger.stats(at: Self.at(20)).medianAnswerSeconds == 120)
  }

  @Test func nothingAnsweredMeansNoMedian() {
    var ledger = Self.ledger()
    ledger.observe("a", .needsYou(reason: .permission), at: Self.at(0), calendar: Self.calendar)
    let stats = ledger.stats(at: Self.at(5))
    #expect(stats.neededYou == 1)
    #expect(stats.medianAnswerSeconds == nil)
  }

  @Test func midnightStartsANewDayAndClipsOpenWork() {
    var ledger = Self.ledger()
    let c = Self.calendar
    let lateEvening = Self.midnight.addingTimeInterval(23 * 3600 + 30 * 60)
    ledger.observe("a", .needsYou(reason: .permission), at: lateEvening.addingTimeInterval(-600), calendar: c)
    ledger.observe("a", .working, at: lateEvening, calendar: c)
    let nextMidnight = Self.midnight.addingTimeInterval(24 * 3600)
    ledger.roll(to: nextMidnight.addingTimeInterval(15 * 60), calendar: c)
    let stats = ledger.stats(at: nextMidnight.addingTimeInterval(15 * 60))
    #expect(stats.dayStart == nextMidnight)
    #expect(stats.agentHoursSeconds == 900.0)
    #expect(stats.agentSeconds == 15 * 60, "only the part after midnight")
    #expect(stats.neededYou == 0)
    #expect(stats.answerCount == 0)
    #expect(stats.medianAnswerSeconds == nil)
    #expect(stats.sessionsActive == 1, "still working, so active today")
  }

  @Test func aSnapshotIsABaselineAndDropsWaitsThatEndedWhileTheHostWasDown() {
    var ledger = Self.ledger()
    let c = Self.calendar
    ledger.observe("a", .needsYou(reason: .permission), at: Self.at(0), calendar: c)
    ledger.observe("b", .needsYou(reason: .permission), at: Self.at(0), calendar: c)
    ledger.observe("c", .working, at: Self.at(0), calendar: c)
    ledger.savedAt = Self.at(10)
    // Host restart at 9:30: open work is closed at the last save, the snapshot reopens what still runs.
    ledger.resumeAfterRestart()
    ledger.baseline(["a": .needsYou(reason: .permission), "b": .idle, "c": .working], at: Self.at(30), calendar: c)
    let stats = ledger.stats(at: Self.at(40))
    #expect(stats.neededYou == 2, "a is the same wait, not a new one")
    #expect(stats.medianAnswerSeconds == nil, "b's answer time is unknown, so it is not counted")
    #expect(stats.agentSeconds == (10 + 10) * 60, "9:00–9:10 before the restart, 9:30–9:40 after")
  }

  @Test func removedSessionsCloseTheirWork() {
    var ledger = Self.ledger()
    ledger.observe("a", .working, at: Self.at(0), calendar: Self.calendar)
    ledger.remove("a", at: Self.at(5), calendar: Self.calendar)
    #expect(ledger.stats(at: Self.at(30)).agentSeconds == 5 * 60)
  }

  @Test func theLedgerRoundTripsThroughJSON() throws {
    var ledger = Self.ledger()
    ledger.observe("a", .working, at: Self.at(0), calendar: Self.calendar)
    ledger.observe("b", .needsYou(reason: .permission), at: Self.at(1), calendar: Self.calendar)
    let data = try JSONEncoder().encode(ledger)
    #expect(try JSONDecoder().decode(TodayLedger.self, from: data) == ledger)
  }
}
