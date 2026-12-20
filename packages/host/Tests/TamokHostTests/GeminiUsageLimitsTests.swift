import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// Gemini plan quotas (TAM-239): official `agy usage --json` parser, bounded throttled CLI reader,
/// Njunis `antigravity` merging, and threshold push alerts. Never spawns the real `agy` binary.
@Suite(.timeLimit(.minutes(5)))
struct GeminiUsageLimitsTests {
  static let now = Date(timeIntervalSince1970: 1_796_722_200) // 2026-12-08T09:30:00Z

  static let sampleJSON = """
  {
    "status": "SUCCESS",
    "command": {
      "name": "usage",
      "data": {
        "groups": [
          {
            "name": "Gemini Models",
            "buckets": [
              {
                "id": "gemini-weekly",
                "name": "Weekly Limit Remaining",
                "window": "weekly",
                "remaining_fraction": 0.9286423325538635,
                "reset_time": "2026-12-15T07:29:34Z"
              },
              {
                "id": "gemini-5h",
                "name": "Five Hour Limit Remaining",
                "window": "5h",
                "remaining_fraction": 0.7345694899559021,
                "reset_time": "2026-12-08T12:29:34Z"
              }
            ]
          },
          {
            "name": "Claude and GPT models",
            "buckets": [
              {
                "id": "3p-weekly",
                "window": "weekly",
                "remaining_fraction": 0.4,
                "reset_time": "2026-12-15T07:29:34Z"
              },
              {
                "id": "3p-5h",
                "window": "5h",
                "remaining_fraction": 0.5,
                "reset_time": "2026-12-08T12:29:34Z"
              }
            ]
          }
        ]
      }
    }
  }
  """

  @Test func parsesRemainingFractionToPercentUsedAndIgnoresThirdPartyGroup() throws {
    let windows = UsageLimitParsers.geminiWindows(Data(Self.sampleJSON.utf8), now: Self.now)
    #expect(windows.map(\.id) == ["gemini:5h", "gemini:weekly"])
    #expect(windows.map(\.agent) == ["gemini", "gemini"])
    #expect(windows.map(\.windowMinutes) == [300, 10080])
    let fiveHour = try #require(windows[0].percentUsed)
    let weekly = try #require(windows[1].percentUsed)
    #expect(Int(fiveHour.rounded()) == 27)
    #expect(Int(weekly.rounded()) == 7)
    #expect(windows[0].resetsAt == ISODate.parse("2026-12-08T12:29:34Z"))
    #expect(windows[1].resetsAt == ISODate.parse("2026-12-15T07:29:34Z"))
    #expect(windows.allSatisfy { $0.capturedAt == Self.now })
  }

  @Test func handlesZeroAndFullRemainingEpochZeroResetAndExpiredWindows() {
    let json = """
    {
      "status": "SUCCESS",
      "command": {
        "name": "usage",
        "data": {
          "groups": [
            {
              "name": "Gemini Models",
              "buckets": [
                {
                  "id": "gemini-5h",
                  "window": "5h",
                  "remaining_fraction": 1,
                  "reset_time": "1970-01-01T00:00:00Z"
                },
                {
                  "id": "gemini-weekly",
                  "window": "weekly",
                  "remaining_fraction": 0,
                  "reset_time": "2026-12-08T08:00:00Z"
                }
              ]
            }
          ]
        }
      }
    }
    """
    let windows = UsageLimitParsers.geminiWindows(Data(json.utf8), now: Self.now)
    #expect(windows.count == 2)
    #expect(windows[0].id == "gemini:5h")
    #expect(windows[0].percentUsed == 0)
    #expect(windows[0].resetsAt == nil)
    #expect(windows[1].id == "gemini:weekly")
    #expect(windows[1].percentUsed == nil, "an expired reset window must be unknown")
    #expect(windows[1].resetsAt == nil)
  }

  @Test func rejectsErrorsMalformedPayloadAndOutOfRangeFractions() {
    let failed = #"{"status":"ERROR","command":{"name":"usage","data":{"groups":[]}}}"#
    #expect(UsageLimitParsers.geminiWindows(Data(failed.utf8), now: Self.now).isEmpty)
    #expect(UsageLimitParsers.geminiWindows(Data("not json".utf8), now: Self.now).isEmpty)
    let outOfRange = """
    {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[
      {"id":"gemini-5h","window":"5h","remaining_fraction":1.5,"reset_time":"2026-12-08T12:29:34Z"},
      {"id":"gemini-weekly","window":"weekly","remaining_fraction":-0.2,"reset_time":"2026-12-15T07:29:34Z"}
    ]}]}}}
    """
    let windows = UsageLimitParsers.geminiWindows(Data(outOfRange.utf8), now: Self.now)
    #expect(windows.map(\.percentUsed) == [nil, nil])
  }
}

@Suite(.timeLimit(.minutes(5)))
struct GeminiUsageReaderTests {
  static let now = GeminiUsageLimitsTests.now
  static let sampleJSON = GeminiUsageLimitsTests.sampleJSON

  @Test func readerInvokesOfficialCLICommandWithBoundsAndFiveMinuteThrottle() async {
    let calls = Mutex<[CommandRequest]>([])
    let runner = FakeCommandRunner { request in
      calls.withLock { $0.append(request) }
      return .ok(Self.sampleJSON)
    }
    let home = URL(fileURLWithPath: "/Users/test")
    let expectedExe = "/Users/test/.local/bin/agy"
    let reader = GeminiUsageReader(
      configuration: .init(homeDirectory: home, environment: [:], timeout: .seconds(8), maxOutputBytes: 128 * 1024),
      runner: runner,
      isExecutable: { $0 == expectedExe }
    )
    let first = await reader.read(now: Self.now)
    #expect(first.map(\.id) == ["gemini:5h", "gemini:weekly"])
    let recorded = calls.withLock { $0 }
    #expect(recorded.count == 1)
    let request = recorded[0]
    #expect(request.executable == expectedExe)
    #expect(request.arguments == ["usage", "--json"])
    #expect(request.timeout == .seconds(8))
    #expect(request.maxOutputBytes == 128 * 1024)

    // Within 5 minutes: served from cache without spawning agy again.
    let cached = await reader.read(now: Self.now.addingTimeInterval(120))
    #expect(cached == first)
    #expect(calls.withLock(\.count) == 1)

    // Past 5 minutes: refreshes from agy.
    let refreshed = await reader.read(now: Self.now.addingTimeInterval(301))
    #expect(refreshed.map(\.id) == ["gemini:5h", "gemini:weekly"])
    #expect(calls.withLock(\.count) == 2)
  }

  @Test func readerDegradesGracefullyWhenMissingErroredOrTruncated() async {
    let calls = Mutex(0)
    let missing = GeminiUsageReader(
      configuration: .init(homeDirectory: URL(fileURLWithPath: "/nonexistent"), environment: [:]),
      runner: FakeCommandRunner { _ in
        calls.withLock { $0 += 1 }
        return .ok(Self.sampleJSON)
      },
      isExecutable: { _ in false }
    )
    #expect(await missing.read(now: Self.now).isEmpty)
    #expect(calls.withLock { $0 } == 0)

    let failing = GeminiUsageReader(
      configuration: .init(executablePath: "/opt/homebrew/bin/agy"),
      runner: FakeCommandRunner { _ in CommandResult(status: 1, stdout: Data(), stderr: Data("offline".utf8)) },
      isExecutable: { $0 == "/opt/homebrew/bin/agy" }
    )
    #expect(await failing.read(now: Self.now).isEmpty)

    let truncated = GeminiUsageReader(
      configuration: .init(executablePath: "/opt/homebrew/bin/agy"),
      runner: FakeCommandRunner { _ in
        CommandResult(status: 0, stdout: Data(Self.sampleJSON.utf8), truncated: true)
      },
      isExecutable: { $0 == "/opt/homebrew/bin/agy" }
    )
    #expect(await truncated.read(now: Self.now).isEmpty)
  }

  @Test func njunisAntigravityEntriesMergeWithNativeGeminiReadings() throws {
    let reset5h = Self.now.addingTimeInterval(3 * 3600)
    let resetWeekly = Self.now.addingTimeInterval(6 * 86400)
    let observedMs = (Self.now.timeIntervalSince1970 - 10) * 1000
    let json = """
    {"sources":[{"tool":"antigravity","availability":"observed","windows":[
      {"limitId":"gemini-5h","limitName":null,"planType":null,"windowMinutes":300,"latestPercent":31,
       "latestObservedAt":\(observedMs),"resetsAt":\(reset5h.timeIntervalSince1970 * 1000)},
      {"limitId":"gemini-weekly","limitName":null,"planType":null,"windowMinutes":10080,"latestPercent":9,
       "latestObservedAt":\(observedMs),"resetsAt":\(resetWeekly.timeIntervalSince1970 * 1000)}
    ]}]}
    """
    let report = try JSONDecoder().decode(NjunisPlanUsage.self, from: Data(json.utf8))
    let olderNative = [UsageWindow(
      id: "gemini:5h", agent: "gemini", windowMinutes: 300, percentUsed: 25,
      resetsAt: reset5h, capturedAt: Self.now.addingTimeInterval(-120)
    )]
    let merged = report.merging(olderNative, at: Self.now)
    #expect(merged.map(\.id) == ["gemini:5h", "gemini:weekly"])
    #expect(merged.map(\.percentUsed) == [31, 9])
    let newerNative = [UsageWindow(
      id: "gemini:5h", agent: "gemini", windowMinutes: 300, percentUsed: 34, resetsAt: reset5h, capturedAt: Self.now
    )]
    #expect(report.merging(newerNative, at: Self.now).first { $0.id == "gemini:5h" }?.percentUsed == 34)
  }

  @Test func staleOpenNjunisGeminiObservationStaysLastKnownUntilReset() throws {
    let resetWeekly = Self.now.addingTimeInterval(4 * 86400)
    let observedAt = Self.now.addingTimeInterval(-21 * 3600)
    let observedMs = observedAt.timeIntervalSince1970 * 1000
    let resetMs = resetWeekly.timeIntervalSince1970 * 1000
    let json = """
    {"sources":[{"tool":"antigravity","availability":"observed","windows":[
      {"limitId":"gemini","limitName":"Gemini Models","planType":null,"windowMinutes":10080,"latestPercent":1,
       "latestObservedAt":\(observedMs),"resetsAt":\(resetMs)}
    ]}]}
    """
    let report = try JSONDecoder().decode(NjunisPlanUsage.self, from: Data(json.utf8))
    let windows = report.merging([], at: Self.now)
    let weekly = try #require(windows.first)
    #expect(weekly.percentUsed == nil)
    #expect(weekly.lastKnownPercent == 1)
    #expect(weekly.observation(at: Self.now) == .lastKnown(1, observedAt: observedAt))
    #expect(weekly.observation(at: resetWeekly) == .reset)
  }

  @Test func sourceCombinesFilesAndGeminiAndNotifierFormatsGeminiAlerts() async throws {
    let directory = try TempDirectory()
    defer { directory.cleanup() }
    let gemini = GeminiUsageReader(
      configuration: .init(executablePath: "/usr/local/bin/agy"),
      runner: FakeCommandRunner { _ in .ok(Self.sampleJSON) },
      isExecutable: { $0 == "/usr/local/bin/agy" }
    )
    let source = UsageLimitsSource.files(
      configuration: .init(
        claudeConfigFile: directory.url.appending(path: "missing/.claude.json"),
        codexDirectory: directory.url.appending(path: "missing/.codex")
      ),
      gemini: gemini
    )
    await source.poll()
    let latest = try #require(await source.latest)
    #expect(latest.windows.map(\.id) == ["gemini:5h", "gemini:weekly"])

    let clock = TestClock(Self.now)
    let transport = FakePushTransport()
    let (store, _) = try await PushFixtures.store()
    let sender = PushSender(devices: store, client: PushFixtures.client(transport, clock: clock))
    let notifier = UsageLimitNotifier(hostName: "studio-mac", sender: sender, now: { clock.now }, log: { _ in })
    let reset = Self.now.addingTimeInterval(3 * 3600)
    let base = UsageWindow(id: "gemini:5h", agent: "gemini", windowMinutes: 300, percentUsed: 60, resetsAt: reset)
    #expect(await notifier.handle(UsageLimits(windows: [base], asOf: clock.now)) == 0)
    var high = base
    high.percentUsed = 84
    clock.advance(60)
    #expect(await notifier.handle(UsageLimits(windows: [high], asOf: clock.now)) == 1)
    let request = try #require(transport.requests.first)
    let json = try #require(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
    let alert = (json["aps"] as? [String: Any])?["alert"] as? [String: Any]
    #expect(alert?["title"] as? String == "Gemini 5-hour limit at 80 %")
    #expect(alert?["body"] as? String == "on studio-mac")
  }
}
