import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct TodayBackfillTests {
  @Test func scrubbedRecordsRecoverTurnsWithoutCountingToolResultsAsPrompts() throws {
    let claude = try TodayTurns.parse(Fixture.data("real/claude/transcript.jsonl"), agent: .claude).intervals
    let codex = try TodayTurns.parse(Fixture.data("real/codex/rollout.jsonl"), agent: .codex).intervals
    #expect(claude.first?.start == ISODate.parse("2026-11-27T18:13:33.923Z"))
    #expect(claude.last?.end == ISODate.parse("2026-11-27T18:26:37.686Z"))
    #expect(claude.count == 1)
    #expect(codex.count == 1)
    #expect(codex.first?.start == ISODate.parse("2026-11-27T06:32:23.182Z"))
    #expect(codex.first?.end == ISODate.parse("2026-11-27T06:46:08.310Z"))
  }

  @Test func startupFindsClosedSessionsAndANewPaneBackfillsByNativeID() async throws {
    let directory = try TempDirectory()
    defer { directory.cleanup() }
    let now = try #require(ISODate.parse("2026-11-27T20:00:00Z"))
    let clock = TestClock(now)
    let claudeID = "de3acd34-ae7c-4abb-8f8d-c1e3b09e4e1c"
    _ = try directory.write(".claude/projects/fixture/\(claudeID).jsonl", Fixture.data("real/claude/transcript.jsonl"))
    let registry = SessionRegistry()
    let tracker = TodayTracker(directory: directory.url, backfillFrom: directory.url, now: { clock.now })
    await tracker.start(registry: registry)
    try await eventually { await tracker.current.agentCount == 1 }
    let first = try #require(await tracker.current.agentHoursSeconds)
    #expect(abs(first - 783.763) < 0.001)
    let codexID = "1fb93c88-8060-449d-82b0-ffdeb1ea1072"
    _ = try directory.write(
      ".codex/sessions/2026/11/27/rollout-example-\(codexID).jsonl",
      Fixture.data("real/codex/rollout.jsonl")
    )
    var session = TodayTrackerTests.session("pane", .working)
    session.agentSessionID = codexID
    await tracker.handle(.sessionUpdated(seq: 1, session: session))
    try await eventually { await tracker.current.agentHoursSeconds ?? 0 > first + 824 }
    clock.advance(60)
    let before = await tracker.current
    #expect(before.isLowerBound == nil)
    #expect(before.agentCount == 2)
    await tracker.stop()
    let restarted = TodayTracker(directory: directory.url, backfillFrom: directory.url, now: { clock.now })
    await restarted.start(registry: registry)
    #expect(await restarted.current.agentHoursSeconds == before.agentHoursSeconds)
    await restarted.stop()
  }

  @Test func omittedMiddleMakesTheKnownTotalALowerBoundUntilMidnight() async throws {
    let directory = try TempDirectory()
    defer { directory.cleanup() }
    let clock = try TestClock(#require(ISODate.parse("2026-11-27T20:00:00Z")))
    let calendar = TodayLedgerTests.calendar
    let padding = String(repeating: " ", count: 4094) + "{}\n"
    func turn(hour: String) -> String {
      """
      {"type":"user","timestamp":"2026-11-27T\(hour):00:00Z","message":{"content":"work"}}
      {"type":"assistant","timestamp":"2026-11-27T\(hour):01:00Z","message":{"stop_reason":"end_turn"}}

      """
    }
    // The 09:00 turn fits in the head. The 12:00 turn falls between the 256 KiB head and the 8 MiB tail.
    let record = turn(hour: "09") + String(repeating: padding, count: 66) + turn(hour: "12")
      + String(repeating: padding, count: 2050)
    _ = try directory.write(".claude/projects/demo/\(UUID()).jsonl", Data(record.utf8), modified: clock.now)
    let tracker = TodayTracker(
      directory: directory.url,
      backfillFrom: directory.url,
      calendar: calendar,
      now: { clock.now }
    )
    await tracker.start(registry: SessionRegistry())
    try await eventually(timeout: .seconds(30)) { await tracker.current.agentCount == 1 }
    let stats = await tracker.current
    #expect(stats.agentHoursSeconds == 60)
    #expect(stats.isLowerBound == true)
    await tracker.stop()
    let restored = TodayTracker(directory: directory.url, calendar: calendar, now: { clock.now })
    #expect(await restored.current.isLowerBound == true)
    clock.advance(86400)
    await restored.tick()
    #expect(await restored.current.isLowerBound == nil)
  }

  @Test func skippedLinesAndAFullParseBudgetReportMissingCoverage() {
    let oversizedLine = Data(repeating: 32, count: 2 * 1024 * 1024 + 1)
    let capped = TodayTurns.parse(oversizedLine, agent: .claude)
    #expect(capped.intervals.isEmpty)
    #expect(capped.incomplete)

    let manyRows = Data(String(repeating: "{}\n", count: 50001).utf8)
    #expect(TodayTurns.parse(manyRows, agent: .codex).incomplete)
    #expect(!TodayTurns.parse(Data("{}".utf8), agent: .codex).incomplete)
  }

  @Test func startupFileBudgetReportsAnOmissionEvenWithoutAnyTurns() async throws {
    let directory = try TempDirectory()
    defer { directory.cleanup() }
    let now = Date()
    let archive = TodayArchive(home: directory.url)
    for _ in 0 ..< 256 {
      _ = try directory.write(".claude/projects/demo/\(UUID()).jsonl", Data())
    }
    let midnight = Calendar.current.startOfDay(for: now)
    let atLimit = await archive.files(since: midnight)
    #expect(atLimit.files.count == 256)
    #expect(!atLimit.incomplete)
    _ = try directory.write(".claude/projects/demo/\(UUID()).jsonl", Data())
    let tracker = TodayTracker(directory: nil, backfillFrom: directory.url, now: { now })
    await tracker.start(registry: SessionRegistry())
    try await eventually { await tracker.current.isLowerBound == true }
    #expect(await tracker.current.agentCount == 0)
    await tracker.stop()
  }

  @Test func preservesUnattributedTimeDuringAnUpgrade() throws {
    var ledger = TodayLedgerTests.ledger()
    let at = TodayLedgerTests.at
    let data = try JSONEncoder().encode(ledger)
    var old = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    old["worked"] = [["start": at(0).timeIntervalSinceReferenceDate, "end": at(10).timeIntervalSinceReferenceDate]]
    ledger = try JSONDecoder().decode(TodayLedger.self, from: JSONSerialization.data(withJSONObject: old))
    ledger.merge([.init(start: at(5), end: at(15))], for: "a", at: at(20))
    ledger.merge([.init(start: at(5), end: at(15))], for: "b", at: at(20))
    #expect(ledger.stats(at: at(20)).agentHoursSeconds == 1500)
    #expect(ledger.stats(at: at(20)).isLowerBound == true)
  }

  @Test func replayAfterRestartMergesAgainstTheSameSessionsLiveInterval() throws {
    let c = TodayLedgerTests.calendar
    let at = TodayLedgerTests.at
    var ledger = TodayLedgerTests.ledger()
    ledger.observe("a", .working, at: at(5), calendar: c)
    ledger.savedAt = at(10)
    let intervals = [TodayLedger.Interval(start: at(0), end: at(8))]
    ledger.merge(intervals, for: "a", at: at(10))
    var restored = try JSONDecoder().decode(TodayLedger.self, from: JSONEncoder().encode(ledger))
    restored.resumeAfterRestart()
    restored.merge(intervals, for: "a", at: at(20))
    restored.merge(intervals, for: "b", at: at(20))
    let stats = restored.stats(at: at(20))
    #expect(stats.agentSeconds == 600)
    #expect(stats.agentHoursSeconds == 1080)
    #expect(stats.agentCount == 2)
  }
}
