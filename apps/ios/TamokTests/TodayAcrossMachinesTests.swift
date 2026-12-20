import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// The Today card across machines (TAM-55): figures add up, the median answer is weighted by waits, and a figure
/// no machine knows stays "—".
@Suite(.timeLimit(.minutes(5)))
struct TodayAcrossMachinesTests {
  static let now = Date(timeIntervalSince1970: 1_800_000_000)

  static func stats(agent: Double, sessions: Int, needed: Int, median: Double?, working: Int = 0) -> TodayStats {
    TodayStats(
      dayStart: now.addingTimeInterval(-36000), agentSeconds: agent, sessionsActive: sessions, neededYou: needed,
      medianAnswerSeconds: median, workingNow: working, asOf: now
    )
  }

  @Test func twoMachinesAddUp() {
    let laptop = TodayMachine(
      id: "mbp", name: "MacBook Pro", stats: Self.stats(agent: 3600, sessions: 4, needed: 9, median: 100),
      receivedAt: Self.now
    )
    let mini = TodayMachine(
      id: "mini", name: "Mac mini", stats: Self.stats(agent: 1800, sessions: 2, needed: 1, median: 600),
      receivedAt: Self.now
    )
    let total = TodaySummary.combined([laptop.summary(at: Self.now), mini.summary(at: Self.now)])
    #expect(total.agentTime == nil, "Older hosts cannot identify overlap between machines")
    #expect(total.sessionsActive == 6)
    #expect(total.neededYou == 10)
    #expect(total.medianAnswer == 100, "nine of the ten waits were on the laptop")
  }

  @Test func agentTimeCountsUpPerMachineWhileItWorks() {
    var working = TodayMachine(
      id: "mini", name: "Mac mini", stats: Self.stats(agent: 600, sessions: 1, needed: 0, median: nil, working: 1),
      receivedAt: Self.now
    )
    var quiet = TodayMachine(
      id: "mbp", name: "MacBook Pro", stats: Self.stats(agent: 60, sessions: 1, needed: 0, median: nil),
      receivedAt: Self.now
    )
    working.stats?.activeIntervals = [DateInterval(start: Self.now.addingTimeInterval(-600), end: Self.now)]
    quiet.stats?.activeIntervals = [DateInterval(start: Self.now.addingTimeInterval(-60), end: Self.now)]
    let later = Self.now.addingTimeInterval(120)
    #expect(TodaySummary.combined([working.summary(at: later), quiet.summary(at: later)]).agentTime == 720)
  }

  @Test func unknownStaysUnknownAndOneMachineIsItself() {
    let missing = TodayMachine(id: "a", name: "A", stats: nil, receivedAt: nil)
    let known = TodayMachine(
      id: "b", name: "B", stats: Self.stats(agent: 60, sessions: 1, needed: 0, median: nil), receivedAt: Self.now
    )
    let total = TodaySummary.combined([missing.summary(at: Self.now), known.summary(at: Self.now)])
    #expect(total.agentTime == 60 && total.sessionsActive == 1 && total.medianAnswer == nil)
    #expect(TodaySummary.combined([missing.summary(at: Self.now)]) == .empty)
    #expect(TodaySummary.combined([]) == .empty)
    #expect(TodaySummary.weightedMedian([(10, 1), (20, 1), (30, 1)]) == 20)
    #expect(TodaySummary.weightedMedian([]) == nil)
  }
}
