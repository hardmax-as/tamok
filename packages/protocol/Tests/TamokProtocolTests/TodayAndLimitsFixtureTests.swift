import Foundation
@testable import TamokProtocol
import Testing

/// Today stats (TAM-49) and usage limits (TAM-45). In their own file and fixtures so other protocol
/// additions do not touch them. Invented numbers; real usage never goes into a fixture.
@Suite(.timeLimit(.minutes(5)))
struct TodayAndLimitsFixtureTests {
  static let sampleDate = GoldenFixtureTests.sampleDate
  static let midnight = Date(timeIntervalSince1970: 1_795_734_000) // 2026-11-27T00:00:00+01:00

  static let today: [ServerFrame] = [
    .todayStats(TodayStats(
      dayStart: midnight,
      agentSeconds: 15120,
      agentHoursSeconds: 25200,
      agentCount: 4,
      sessionsActive: 6,
      neededYou: 9, answerCount: 7,
      medianAnswerSeconds: 100,
      workingNow: 2,
      asOf: sampleDate
    )),
    // A quiet morning: nothing answered yet, so no median.
    .todayStats(TodayStats(
      dayStart: midnight,
      agentSeconds: 0,
      sessionsActive: 0,
      neededYou: 0,
      medianAnswerSeconds: nil,
      workingNow: 0,
      asOf: sampleDate
    )),
  ]

  static let limits = ServerFrame.usageLimits(UsageLimits(
    windows: [
      UsageWindow(
        id: "claude:weekly_all",
        agent: "claude",
        windowMinutes: 10080,
        percentUsed: 37,
        resetsAt: sampleDate.addingTimeInterval(4 * 86400 + 20 * 3600),
        capturedAt: sampleDate.addingTimeInterval(-600)
      ),
      UsageWindow(
        id: "claude:weekly_scoped:Fable",
        agent: "claude",
        windowMinutes: 10080,
        model: "Fable",
        percentUsed: 7,
        resetsAt: sampleDate.addingTimeInterval(4 * 86400 + 20 * 3600),
        capturedAt: sampleDate.addingTimeInterval(-600)
      ),
      // Unknown: the cache was too old. No percent, no reset time.
      UsageWindow(id: "claude:session", agent: "claude", windowMinutes: 300, percentUsed: nil, resetsAt: nil),
      UsageWindow(
        id: "codex:codex:primary",
        agent: "codex",
        windowMinutes: 10080,
        percentUsed: 21,
        resetsAt: sampleDate.addingTimeInterval(2 * 86400),
        plan: "pro",
        capturedAt: sampleDate.addingTimeInterval(-3600)
      ),
    ],
    asOf: sampleDate
  ))

  @Test func todayStatsFramesMatchGoldenFile() throws {
    try assertGolden(Self.today, file: "server-today-stats.v1.json")
    #expect(Self.today[0].seq == nil)
  }

  @Test func usageLimitsFrameMatchesGoldenFile() throws {
    try assertGolden(Self.limits, file: "server-usage-limits.v1.json")
    #expect(Self.limits.seq == nil)
  }

  /// Every optional field may be absent, so a host that knows less still decodes.
  @Test func aMinimalUsageWindowDecodes() throws {
    let json = Data(#"{"id":"codex:x","agent":"codex"}"#.utf8)
    let window = try WireCoding.decoder().decode(UsageWindow.self, from: json)
    #expect(window.percentUsed == nil && window.resetsAt == nil && window.windowMinutes == nil)
  }

  private func assertGolden<T: Codable & Equatable>(_ value: T, file: String) throws {
    let url = GoldenFixtureTests.fixtures.appending(path: file)
    let encoded = try WireCoding.encoder().encode(value)
    if ProcessInfo.processInfo.environment["TAMOK_RECORD_FIXTURES"] == "1" {
      try encoded.write(to: url)
    }
    let golden = try Data(contentsOf: url)
    #expect(try WireCoding.decoder().decode(T.self, from: golden) == value)
    #expect(encoded == golden, "Encoded frame differs from \(file); re-record only for a deliberate protocol change")
  }
}
