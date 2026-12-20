import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// TAM-49 and TAM-45 in the app's store: frames are validated, kept and forgotten on reset; agent time
/// counts up between frames only while an agent works; the demo host sends both.
@Suite(.timeLimit(.minutes(5)))
struct TodayAndLimitsClientTests {
  static let now = Date(timeIntervalSince1970: 1_795_858_200)

  static func stats(seconds: Double = 600, working: Int = 1, median: Double? = 90) -> TodayStats {
    TodayStats(
      dayStart: now.addingTimeInterval(-36000), agentSeconds: seconds, sessionsActive: 2, neededYou: 3,
      medianAnswerSeconds: median, workingNow: working, asOf: now
    )
  }

  @Test func theStoreKeepsValidStatsAndForgetsThemOnReset() {
    let store = HostStore()
    store.apply(.todayStats(Self.stats()), at: Self.now)
    #expect(store.todayStats?.neededYou == 3)
    #expect(store.todayStatsReceivedAt == Self.now)
    store.apply(.todayStats(Self.stats(seconds: -.infinity)), at: Self.now)
    #expect(store.todayStats?.agentSeconds == 600, "an invalid frame is ignored")
    store.reset()
    #expect(store.todayStats == nil && store.usageLimits == nil)
  }

  @Test func anImpossibleMedianBecomesUnknown() {
    // Nil in a valid frame means no answers yet. An invalid median must not be turned into that claim.
    #expect(TodayStatsSanitizer.sanitized(Self.stats(median: .nan)) == nil)
    #expect(TodayStatsSanitizer.sanitized(Self.stats(median: -1)) == nil)
    #expect(TodayStatsSanitizer.sanitized(Self.stats(median: nil)) != nil)
  }

  @Test func agentTimeCountsUpOnlyWhileAgentsWork() {
    let later = Self.now.addingTimeInterval(45)
    #expect(TodayStatsSanitizer.agentSeconds(Self.stats(), receivedAt: Self.now, now: later) == 645)
    #expect(TodayStatsSanitizer.agentSeconds(Self.stats(working: 0), receivedAt: Self.now, now: later) == 600)
    #expect(TodayStatsSanitizer.agentSeconds(Self.stats(), receivedAt: Self.now, now: Self.now - 10) == 600)
  }

  @Test func usageLimitsAreCappedAndOutOfRangePercentIsUnknown() {
    let store = HostStore()
    let windows = (0 ..< 60).map {
      UsageWindow(
        id: "codex:\($0)", agent: "codex", windowMinutes: 0, model: String(repeating: "m", count: 300),
        percentUsed: $0 == 0 ? 140 : 12, resetsAt: nil
      )
    }
    store.apply(.usageLimits(UsageLimits(windows: windows, asOf: Self.now)), at: Self.now)
    let kept = store.usageLimits?.windows ?? []
    #expect(kept.count == UsageLimitsSanitizer.maxWindows)
    #expect(kept[0].percentUsed == nil)
    #expect(kept[1].percentUsed == 12)
    #expect(kept[1].windowMinutes == nil)
    #expect((kept[1].model?.count ?? 0) <= UsageLimitsSanitizer.maxText)
  }

  @Test func theStoreRetainsAValidHistoricalObservationUntilReset() throws {
    let store = HostStore()
    let captured = Self.now - 23 * 3600
    let reset = Self.now + 2 * 86400
    var weekly = UsageWindow(
      id: "claude:weekly_all",
      agent: "claude",
      windowMinutes: 10080,
      percentUsed: nil,
      resetsAt: reset,
      capturedAt: captured
    )
    weekly.lastKnownPercent = 73
    let frame = ServerFrame.usageLimits(UsageLimits(windows: [weekly], asOf: Self.now))
    let data = try WireCoding.wireEncoder().encode(frame)
    try store.apply(WireCoding.decoder().decode(ServerFrame.self, from: data), at: Self.now)
    let row = try #require(store.usageLimits?.windows.first)
    #expect(row.percentUsed == nil)
    #expect(row.observation(at: Self.now) == .lastKnown(73, observedAt: captured))
    #expect(row.observation(at: reset) == .reset)
    weekly.lastKnownPercent = 101
    store.apply(.usageLimits(UsageLimits(windows: [weekly], asOf: Self.now)), at: Self.now)
    #expect(store.usageLimits?.windows.first?.observation(at: Self.now) == .unknown)
  }

  @Test func theDemoHostSendsTodayStatsAndUsageLimitsAfterHello() async throws {
    let host = DemoHost(now: Self.now, earningsInterval: .seconds(3600))
    let transport = DemoTransport(host: host)
    try await transport.connect()
    try await transport.send(.hello(Hello(deviceId: "demo", lastSeq: nil)))
    var today: TodayStats?
    var limits: UsageLimits?
    for _ in 0 ..< 8 where today == nil || limits == nil {
      switch try await transport.receive() {
      case let .todayStats(value): today = value
      case let .usageLimits(value): limits = value
      default: break
      }
    }
    #expect(today?.neededYou == 9)
    #expect(limits?.windows.contains { $0.agent == "codex" } == true)
    await transport.close()
  }
}
