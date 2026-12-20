import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// TAM-49: the tracker feeds the ledger from registry frames, keeps the day in the data directory (0600)
/// so a host restart does not zero it, and publishes `TodayStats` to clients.
@Suite(.timeLimit(.minutes(5)))
struct TodayTrackerTests {
  static let calendar = TodayLedgerTests.calendar

  static func session(_ id: String, _ state: SessionState) -> SessionSummary {
    SessionSummary(
      id: id, title: "t", agent: "claude", source: "zmx", cwd: nil, state: state,
      statusSource: .hook, updatedAt: TodayLedgerTests.nine
    )
  }

  static func tracker(_ directory: URL, _ clock: TestClock) -> TodayTracker {
    TodayTracker(directory: directory, calendar: calendar, now: { clock.now })
  }

  @Test func framesBecomeStatsAndSurviveARestart() async throws {
    let directory = try makeTempDirectory()
    let clock = TestClock(TodayLedgerTests.nine)
    let first = Self.tracker(directory, clock)
    await first.handle(.snapshot(seq: 1, sessions: [Self.session("zmx:secret-repo", .working)]))
    clock.advance(600)
    let waiting = Self.session("zmx:secret-repo", .needsYou(reason: .permission))
    await first.handle(.sessionUpdated(seq: 2, session: waiting))
    clock.advance(90)
    await first.handle(.sessionUpdated(seq: 3, session: Self.session("zmx:secret-repo", .working)))
    clock.advance(300)
    await first.tick()
    let before = await first.current
    #expect(before.agentSeconds == 900)
    #expect(before.neededYou == 1)
    #expect(before.medianAnswerSeconds == 90)
    #expect(before.sessionsActive == 1)

    let file = directory.appending(path: TodayTracker.fileName)
    #expect(SecureFile.permissions(of: file) == 0o600)
    let raw = try String(contentsOf: file, encoding: .utf8)
    #expect(!raw.contains("secret-repo"), "the file names no session")

    // The host restarts 2 minutes later; the session is idle by then.
    clock.advance(120)
    let second = Self.tracker(directory, clock)
    await second.handle(.snapshot(seq: 1, sessions: [Self.session("zmx:secret-repo", .idle)]))
    let after = await second.current
    #expect(after.agentSeconds == 900, "work up to the last save is kept, the unknown gap is not counted")
    #expect(after.neededYou == 1)
    #expect(after.medianAnswerSeconds == 90)
    #expect(after.sessionsActive == 1)
  }

  @Test func aFileFromYesterdayStartsAFreshDay() async throws {
    let directory = try makeTempDirectory()
    let clock = TestClock(TodayLedgerTests.nine)
    let first = Self.tracker(directory, clock)
    await first.handle(.snapshot(seq: 1, sessions: [Self.session("a", .needsYou(reason: .input))]))
    clock.advance(24 * 3600)
    let second = Self.tracker(directory, clock)
    await second.handle(.snapshot(seq: 1, sessions: []))
    let stats = await second.current
    #expect(stats.dayStart == TodayLedgerTests.midnight.addingTimeInterval(24 * 3600))
    #expect(stats.neededYou == 0)
  }

  @Test func subscribersGetTheCurrentValueAndChanges() async throws {
    let clock = TestClock(TodayLedgerTests.nine)
    let tracker = try Self.tracker(makeTempDirectory(), clock)
    let subscription = await tracker.subscribe()
    #expect(subscription.current.neededYou == 0)
    await tracker.handle(.snapshot(seq: 1, sessions: [Self.session("a", .needsYou(reason: .permission))]))
    var iterator = subscription.stream.makeAsyncIterator()
    let next = await iterator.next()
    #expect(next?.neededYou == 1)
    await tracker.unsubscribe(subscription.id)
  }

  @Test func whileAgentsWorkATickPublishesTheGrowingTime() async throws {
    let clock = TestClock(TodayLedgerTests.nine)
    let tracker = try Self.tracker(makeTempDirectory(), clock)
    await tracker.handle(.snapshot(seq: 1, sessions: [Self.session("a", .working)]))
    let subscription = await tracker.subscribe()
    clock.advance(60)
    await tracker.tick()
    var iterator = subscription.stream.makeAsyncIterator()
    #expect(await iterator.next()?.agentSeconds == 60)
  }
}
