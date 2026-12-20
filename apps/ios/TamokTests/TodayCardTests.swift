import Foundation
@testable import Tamok
import TamokProtocol
import Testing

/// The Today card's model, its formatting and which page it shows.
@Suite(.timeLimit(.minutes(5)))
struct TodayCardTests {
  @Test func missingFiguresReadAsADash() {
    let empty = TodaySummary.empty
    #expect(TodayFormat.duration(empty.agentTime) == "—")
    #expect(TodayFormat.count(empty.sessionsActive) == "—")
    #expect(TodayFormat.times(empty.neededYou) == "—")
    #expect(TodayFormat.duration(empty.medianAnswer) == "—")
    #expect(empty.medianAnswerLabel == "—")
    #expect(empty.spokenMedianAnswer == "unknown")
    #expect(TodayFormat.spokenDuration(nil) == "unknown")
    #expect(TodayFormat.duration(-5) == "—")
  }

  nonisolated static let durations: [(Double, String)] = [
    (0, "0 s"), (45, "45 s"), (100, "1 min 40 s"), (120, "2 min"), (2280, "38 min"),
    (3600, "1 h"), (15120, "4 h 12 min"),
  ]

  @Test(arguments: durations)
  func durationsAreShortAndReadable(seconds: Double, text: String) {
    #expect(TodayFormat.duration(seconds) == text)
  }

  @Test func countsAndTimes() {
    #expect(TodayFormat.count(6) == "6")
    #expect(TodayFormat.times(9) == "9×")
    #expect(TodayFormat.times(0) == "None yet")
    #expect(TodayFormat.count(0) == "None yet")
  }

  @Test func theHostsStatsFillEveryFigureAndAgentTimeCountsUpWhileWorking() {
    let received = Date(timeIntervalSince1970: 1_795_858_200)
    let stats = TodayStats(
      dayStart: received.addingTimeInterval(-36000), agentSeconds: 4 * 3600 + 11 * 60,
      agentHoursSeconds: 86400, agentCount: 9, sessionsActive: 6,
      neededYou: 9, medianAnswerSeconds: 100, workingNow: 2, asOf: received
    )
    let summary = TodaySummary(stats: stats, receivedAt: received, now: received.addingTimeInterval(60))
    #expect(TodayFormat.duration(summary.agentTime) == "4 h 12 min")
    #expect(TodayFormat.duration(summary.agentHours) == "24 h 2 min")
    #expect(summary.agentCount == 9)
    #expect(TodayFormat.count(summary.sessionsActive) == "6")
    #expect(TodayFormat.times(summary.neededYou) == "9×")
    #expect(TodayFormat.duration(summary.medianAnswer) == "1 min 40 s")
  }

  @Test func withoutStatsFiguresAreUnknownButAKnownEmptyDayExplainsWhy() {
    #expect(TodaySummary(stats: nil, receivedAt: nil, now: Date()) == .empty)
    let quiet = TodayStats(
      dayStart: Date(), agentSeconds: 0, sessionsActive: 0, neededYou: 0, medianAnswerSeconds: nil,
      workingNow: 0, asOf: Date()
    )
    let summary = TodaySummary(stats: quiet, receivedAt: Date(), now: Date())
    #expect(summary.medianAnswerLabel == "No answers yet")
    #expect(summary.spokenMedianAnswer == "No answers yet")
    #expect(TodayFormat.times(summary.neededYou) == "None yet")
    #expect(TodayFormat.count(summary.sessionsActive) == "None yet")
  }

  @Test func combinedMachinesDistinguishNoAnswersFromAnUnavailableMachine() {
    let now = Date()
    let quiet = TodaySummary(stats: TodayStats(
      dayStart: now, agentSeconds: 0, sessionsActive: 0, neededYou: 0, medianAnswerSeconds: nil,
      workingNow: 0, asOf: now
    ), receivedAt: now, now: now)
    #expect(TodaySummary.combined([quiet, quiet]).medianAnswerLabel == "No answers yet")
    #expect(TodaySummary.combined([quiet, .empty]).medianAnswerLabel == "—")
    #expect(TodaySummary.combined([quiet, TodaySummary(medianAnswer: 45)]).medianAnswerLabel == "45 s")
  }

  @Test func combinedAnswersUseCompletedWaitsAndPreserveUnknownCountsFromOlderHosts() {
    let now = Date()
    let stats = TodayStats(
      dayStart: now,
      agentSeconds: 0,
      sessionsActive: 2,
      neededYou: 5,
      answerCount: 3,
      medianAnswerSeconds: 20,
      workingNow: 0,
      asOf: now
    )
    let known = TodaySummary(stats: stats, receivedAt: now, now: now)
    var legacy = stats
    legacy.answerCount = nil
    #expect(TodaySummary.combined([known, known]).answers == 6)
    #expect(TodaySummary.combined([known, TodaySummary(stats: legacy, receivedAt: now, now: now)]).answers == nil)
  }

  @Test func oldLimitsPagePreferenceFallsBackToToday() {
    #expect(TodayPage.resolve(stored: "limits", available: TodayPage.allCases) == .today)
  }

  @Test func invitationRequiresAgentTimeAndSevenDaysBetweenAppearances() {
    let now = Date.now
    let last = now.timeIntervalSince1970
    func eligible(_ seconds: Double?, _ shown: Double, _ hidden: Bool = false) -> Bool {
      NjunisInvitation.eligible(seconds: seconds, lastShown: shown, hidden: hidden, now: now)
    }
    #expect(!eligible(nil, 0))
    #expect(!eligible(3599, 0))
    #expect(eligible(3600, 0))
    #expect(!eligible(3600, last - 7 * 86400 + 1))
    #expect(eligible(3600, last - 7 * 86400))
    #expect(!eligible(7200, last - 30 * 86400, true))
  }

  @Test func earningsIsAPageOnlyWhenTheHostSendsEarnings() {
    #expect(TodayPage.available(hasEarnings: false) == [.today])
    #expect(TodayPage.available(hasEarnings: true) == [.today, .earnings])
  }

  @Test func theChoiceIsKeptButOnlyShownWhenAvailable() {
    let both = TodayPage.available(hasEarnings: true)
    let todayOnly = TodayPage.available(hasEarnings: false)
    #expect(TodayPage.resolve(stored: "earnings", available: both) == .earnings)
    #expect(TodayPage.resolve(stored: "earnings", available: todayOnly) == .today)
    #expect(TodayPage.resolve(stored: "today", available: both) == .today)
    // Unknown or missing values fall back to the default.
    #expect(TodayPage.resolve(stored: "", available: both) == .today)
    #expect(TodayPage.resolve(stored: "usage", available: both) == .today)
  }
}
