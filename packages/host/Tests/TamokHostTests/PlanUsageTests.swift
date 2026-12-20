import Foundation
import Hummingbird
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct PlanUsageTests {
  static let now = Date(timeIntervalSince1970: 1_795_859_231.715)

  func report(_ name: String) throws -> NjunisPlanUsage {
    try JSONDecoder().decode(NjunisPlanUsage.self, from: Fixture.data("real/njunis/plan-usage-\(name).json"))
  }

  @Test func recordedClaudeObservationRemainsLastKnownOnlyUntilReset() throws {
    let report = try report("billing")
    let live = report.merging([], at: Self.now)
    #expect(live.map(\.percentUsed) == [42, 37, 21])
    #expect(live.map(\.windowMinutes) == [300, 10080, 10080])
    #expect(live.first?.resetsAt == Date(timeIntervalSince1970: 1_795_862_831.715))
    let expired = report.merging([], at: Self.now + 3600)
    #expect(expired.count == 3)
    #expect(expired.map(\.percentUsed) == [nil, nil, nil])
    let weekly = expired[1]
    let captured = try #require(weekly.capturedAt)
    #expect(weekly.observation(at: Self.now + 3600) == .lastKnown(37, observedAt: captured))
    let reset = try #require(weekly.resetsAt)
    #expect(report.merging([], at: reset)[1].observation(at: reset) == .reset)
  }

  @Test func unavailableCodexAndExpiredClaudeFallBackToFiles() throws {
    let codex = UsageLimitAlertTests.window(68)
    let report = try report("tracking")
    let rows = report.merging([codex], at: Self.now)
    #expect(rows.map(\.percentUsed) == [nil, 37, 68])
    #expect(rows.last == codex)
  }

  @Test func newerUsableReadingWinsForClaudeAndCodex() throws {
    let report = try report("billing")
    var local = report.merging([], at: Self.now)
    try #require(local.count == 3)
    local[2].id = "codex:codex:primary"
    for index in local.indices {
      local[index].percentUsed = 9
      local[index].capturedAt = Self.now
    }
    #expect(report.merging(local, at: Self.now).map(\.percentUsed) == [9, 9, 9])
    for index in local.indices {
      local[index].capturedAt = Self.now - 1800
    }
    let merged = report.merging(local, at: Self.now)
    #expect(merged.map(\.percentUsed) == [42, 37, 21])
    #expect(merged.last?.id == "codex:codex:primary")
  }

  @Test func nullMeasurementDoesNotHideAValidSiblingOrTurnIntoZero() throws {
    let body = try Fixture.data("real/njunis/plan-usage-billing.json")
    let template = try #require(String(bytes: body, encoding: .utf8))
    let json = template.replacingOccurrences(
      of: #""latestPercent": 42"#,
      with: #""latestPercent": null"#
    )
    let report = try JSONDecoder().decode(NjunisPlanUsage.self, from: Data(json.utf8))
    #expect(report.merging([], at: Self.now).map(\.percentUsed) == [nil, 37, 21])
  }

  @Test func namedWindowWithNullResetUsesMeasuredPercent() throws {
    let json = """
    {"sources":[{"tool":"claude_code","availability":"observed","windows":[{
    "limitId":"","limitName":"Fable","planType":"max","windowMinutes":10080,
    "latestPercent":63,"peakPercent":98,"latestObservedAt":1795859230000,"resetsAt":null}]}]}
    """
    let report = try JSONDecoder().decode(NjunisPlanUsage.self, from: Data(json.utf8))
    let rows = report.merging([UsageLimitParsers.claudeUnknown], at: Self.now)
    #expect(rows.count == 1)
    let row = try #require(rows.first)
    #expect(row.model == "Fable")
    #expect(row.plan == "max")
    #expect(row.percentUsed == 63)
    #expect(row.resetsAt == nil)
    #expect(report.merging([], at: Self.now + 3600).first?.percentUsed == nil)
    #expect(report.merging([], at: Self.now - 60).first?.percentUsed == nil)
  }

  @Test func pollPublishesLiveClaudeOverAFreshCacheAndFallsBackWhenUnavailable() async throws {
    let directory = try TempDirectory()
    defer { directory.cleanup() }
    let cache = """
    {"cachedUsageUtilization":{"fetchedAtMs":1795857500000,"utilization":{"limits":[
      {"kind":"weekly_all","group":"weekly","percent":15,"resets_at":"2026-12-03T03:00:00Z"}
    ]}}}
    """
    let cacheFile = try directory.write("home/.claude.json", cache)
    let reader = UsageLimitsSourceTests.reader(directory)
    let daemon = FakeNjunis(windows: .starting(at: Self.now))
    let client = NjunisClient(
      location: .init(baseURL: URL(fileURLWithPath: "/"), tokenPath: "fixture"),
      transport: daemon, readToken: { _ in "fixture" }
    )
    let source = UsageLimitsSource(client: client, now: { Self.now }, read: { reader.read(now: $0) })
    let readings = LockedValue<[UsageWindow]>([])
    await source.setOnReading { readings.value = $0.windows }
    await source.poll()
    #expect(readings.value.filter { $0.id == "claude:weekly_all" }.map(\.percentUsed) == [37])
    try Data(cache.replacingOccurrences(of: "1795857500000", with: "1795859230000").utf8).write(to: cacheFile)
    daemon.mode = .down
    await source.poll()
    #expect(readings.value.map(\.percentUsed) == [15])
    #expect(await source.latest?.windows == readings.value)
    #expect(readings.value.first?.history?.map(\.percent) == [37, 15])

    try FileManager.default.removeItem(at: cacheFile)
    await source.poll()
    #expect(await source.latest?.windows == [])
    #expect(readings.value.isEmpty)
  }

  @Test func lastKnownWeeklyDoesNotReplaceAnotherAccountOrAFreshScopedWindow() throws {
    let report = try report("billing")
    let at = Self.now + 2 * 86400
    let cache = try Fixture.data("real/claude/claude-usage-cache.json")
    var local = UsageLimitParsers.claudeWindows(cache, now: at)
    local[0].resetsAt = at + 1000
    local[1].percentUsed = 8
    local[1].capturedAt = at
    let rows = report.merging(local, at: at)
    #expect(rows[0] == local[0])
    #expect(rows[1] == local[1])
    #expect(rows.first { $0.id == "claude:weekly_all#2" }?.lastKnownPercent == 37)
  }

  /// Opt-in release smoke check on a host with an open, observed global Claude weekly window.
  /// Read only the enabled aggregate integration and the Claude cache. No sessions or pairing.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["TAMOK_CLAUDE_USAGE_IT"] == "1"))
  func configuredHostPublishesTheObservedClaudeWeeklyWindow() async throws {
    let settings = try #require(try HostConfig.load().njunis)
    let client = try #require(SourceRegistration.njunisClient(fixtures: false, settings: settings))
    let now = Date()
    let report = try await client.planUsage(now: now)
    let global = report.sources.first { $0.tool == "claude_code" }?.windows.first {
      $0.windowMinutes == 10080 && $0.limitName == nil && $0.limitId.isEmpty
    }
    let observation = try #require(global)
    let percent = try #require(observation.latestPercent)
    let observed = Date(timeIntervalSince1970: observation.latestObservedAt / 1000)
    let reset = try #require(observation.resetsAt.map { Date(timeIntervalSince1970: $0 / 1000) })
    try #require(reset > now)
    let directory = try TempDirectory()
    defer { directory.cleanup() }
    let source = UsageLimitsSource.files(client: client, configuration: .init(codexDirectory: directory.url))
    await source.poll()
    let published = await source.latest?.windows.first { $0.id == "claude:weekly_all" }
    let weekly = try #require(published)
    let captured = try #require(weekly.capturedAt)
    #expect(captured >= observed)
    if captured == observed {
      #expect(weekly.observation(at: now).percent == percent)
      #expect(weekly.resetsAt == reset)
    } else {
      #expect(weekly.observation(at: now).percent != nil)
    }
  }

  @Test func slowDaemonTimesOutAndPreservesNativeCodex() async throws {
    let received = LockedValue(false)
    let bytes = try Fixture.data("real/njunis/plan-usage-billing.json")
    let report = try #require(String(bytes: bytes, encoding: .utf8))
    let router = Router()
    router.get("/healthz") { _, _ in #"{"apiVersion":1}"# }
    router.get("/plan-usage") { _, _ in
      received.value = true
      try await Task.sleep(for: .seconds(3))
      return report
    }
    let (ports, bound) = AsyncStream.makeStream(of: Int.self)
    let app = Application(
      router: router, configuration: .init(address: .hostname("127.0.0.1", port: 0)),
      onServerRunning: { channel in
        if let port = channel.localAddress?.port {
          bound.yield(port)
        }
        bound.finish()
      }
    )
    let server = Task { try await app.run() }
    defer { server.cancel() }
    var iterator = ports.makeAsyncIterator()
    let port = try #require(await iterator.next())
    let base = try #require(URL(string: "http://127.0.0.1:\(port)"))
    let client = NjunisClient(
      location: .init(baseURL: base, tokenPath: "fixture"),
      transport: URLSessionNjunisTransport(planUsageTimeout: .milliseconds(500)), readToken: { _ in "fixture" }
    )
    let codex = UsageLimitAlertTests.window(68)
    let source = UsageLimitsSource(client: client, now: { Self.now }, read: { UsageLimits(windows: [codex], asOf: $0) })
    await source.poll()
    #expect(received.value)
    #expect(await source.latest?.windows == [codex])
  }

  @Test func pollRequestsTheLastWeekAndUnsupportedVersionsSkipPlanUsage() async {
    let daemon = FakeNjunis(windows: .starting(at: Self.now, calendar: NjunisFixture.utc))
    let client = NjunisClient(
      location: .init(baseURL: URL(fileURLWithPath: "/"), tokenPath: "fixture"),
      transport: daemon, readToken: { _ in "fixture" }
    )
    let codex = UsageLimitAlertTests.window(68)
    let source = UsageLimitsSource(client: client, now: { Self.now }, read: { UsageLimits(windows: [codex], asOf: $0) })
    await source.poll()
    #expect(await source.latest?.windows.first?.percentUsed == 42)
    #expect(daemon.requests.map(\.path) == ["/healthz", "/plan-usage"])
    #expect(daemon.requests.last?.window == .planUsage)
    #expect(daemon.requests.last?.from == NjunisClient.milliseconds(Self.now - 7 * 86400))
    #expect(daemon.requests.last?.to == NjunisClient.milliseconds(Self.now))
    #expect(daemon.requests.last?.bearer == "fixture")
    daemon.mode = .body(Data(#"{"apiVersion":2}"#.utf8))
    await source.poll()
    #expect(daemon.requests.map(\.path) == ["/healthz", "/plan-usage", "/healthz"])
    #expect(await source.latest?.windows == [codex])
  }
}
