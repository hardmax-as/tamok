import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// TAM-49 and TAM-45 end to end over the WebSocket: a client gets today's figures and the usage limits
/// after the snapshot, and today's figures follow the fixture sessions' status changes.
@Suite(.timeLimit(.minutes(5)))
struct TodayAndLimitsHostTests {
  @Test func aClientGetsTodayStatsAndUsageLimitsAfterTheSnapshot() async throws {
    let limits = UsageLimitsSource { FixtureDemo.usageLimits(now: $0) }
    let host = try await TestHost.start(limits: limits)
    defer { Task { await host.stop() } }
    try await eventually { await limits.latest != nil }
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    let frames = try await client.receive { $0.todayStats != nil && $0.usageLimits != nil }
    guard case .snapshot = frames.first else {
      Issue.record("expected the snapshot first")
      return
    }
    #expect(frames.usageLimits?.windows.map(\.id).contains("codex:codex:primary") == true)
    let today = frames.todayStats
    #expect(today?.sessionsActive ?? 0 >= 1, "the demo fixture has a working session")

    // A session starts needing you: the count follows.
    #expect(today?.agentHoursSeconds != nil && today?.agentCount ?? 0 > 0)
    #expect(today?.agentHoursSeconds ?? 0 >= today?.agentSeconds ?? 0)
    let neededBefore = today?.neededYou ?? 0
    var waiting = FixtureDemo.auth(source: "fixture", now: Date()).session
    waiting.state = .needsYou(reason: .permission)
    waiting.updatedAt = Date()
    await host.fixture.add(waiting)
    let next = try await client.receive(timeout: .seconds(5)) { frame -> TodayStats? in
      if case let .todayStats(value) = frame, value.neededYou > neededBefore {
        return value
      }
      return nil
    }
    #expect(next.neededYou == neededBefore + 1)
  }

  @Test func pairedPhoneReceivesTheLastObservedWeeklyWindowAndSeparateFileWindows() async throws {
    let now = PlanUsageTests.now + 23 * 3600
    let directory = try TempDirectory()
    defer { directory.cleanup() }
    _ = try directory.write("home/.claude.json", Fixture.data("real/claude/claude-usage-cache.json"))
    _ = try directory.write(
      "home/.codex/sessions/2026/11/28/rollout-example.jsonl",
      Fixture.data("real/codex/rollout-rate-limits.jsonl")
    )
    let reader = UsageLimitsSourceTests.reader(directory)
    let daemon = FakeNjunis(windows: .starting(at: now))
    let source = UsageLimitsSource(client: NjunisClient(
      location: .init(baseURL: URL(fileURLWithPath: "/"), tokenPath: "fixture"),
      transport: daemon, readToken: { _ in "fixture" }
    ), now: { now }, read: { reader.read(now: $0) })
    let host = try await TestHost.start(limits: source)
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    let frames = try await client.receive { $0.usageLimits != nil }
    let rows = try #require(frames.usageLimits?.windows)
    let weekly = try #require(rows.first { $0.id == "claude:weekly_all" })
    // The v1 wire codec carries dates at whole-second precision.
    let captured = Date(timeIntervalSince1970: 1_795_858_457)
    #expect(weekly.percentUsed == nil, "An older phone must not show a historical percentage as current")
    #expect(weekly.observation(at: now) == .lastKnown(37, observedAt: captured))
    #expect(weekly.resetsAt == Date(timeIntervalSince1970: 1_796_266_800))
    #expect(weekly.model == nil && weekly.windowMinutes == 10080)
    let scoped = try #require(rows.first { $0.model == "Fable" })
    #expect(scoped.percentUsed == nil)
    #expect(rows.first { $0.id == "codex:codex:primary" }?.percentUsed == 21)
  }

  @Test func fixtureModeServesInventedUsageLimits() async {
    let demo = SourceRegistration.usageLimits(fixtures: true)
    await demo.poll()
    #expect(await demo.latest?.windows.count == 4)
    #expect(await demo.latest?.windows.first { $0.id == "claude:session" }?.percentUsed == 42)
  }
}

private extension [ServerFrame] {
  var todayStats: TodayStats? {
    lazy.compactMap { frame -> TodayStats? in
      guard case let .todayStats(value) = frame else { return nil }
      return value
    }.first
  }

  var usageLimits: UsageLimits? {
    lazy.compactMap { frame -> UsageLimits? in
      guard case let .usageLimits(value) = frame else { return nil }
      return value
    }.first
  }
}
