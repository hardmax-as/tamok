import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// TAM-45: usage limits from scrubbed real files (docs/versions/2026-11-28-codex-rate-limits.md,
/// docs/versions/2026-11-28-claude-usage-cache.md). Unknown is nil, never 0 or a stale number.
@Suite(.timeLimit(.minutes(5)))
struct UsageLimitParserTests {
  /// `resets_at` of the weekly window in the real Codex fixture (2026-12-02T…Z).
  static let codexReset = Date(timeIntervalSince1970: 1_796_011_335)
  /// `fetchedAtMs` in the real Claude fixture.
  static let claudeFetched = Date(timeIntervalSince1970: 1_795_786_792.635)

  // MARK: Codex

  @Test func codexRateLimitsFromARealRollout() throws {
    let readings = try UsageLimitParsers.codexReadings(Fixture.data("real/codex/rollout-rate-limits.jsonl"))
    #expect(readings.count == 1)
    let reading = try #require(readings.first)
    #expect(reading.limitID == "codex")
    #expect(reading.plan == "pro")
    #expect(reading.primary == .init(usedPercent: 21, windowMinutes: 10080, resetsAt: Self.codexReset))
    #expect(reading.secondary == nil)
    #expect(reading.at != nil)
  }

  @Test func codexWindowsBeforeAndAfterTheReset() throws {
    let readings = try UsageLimitParsers.codexReadings(Fixture.data("real/codex/rollout-rate-limits.jsonl"))
    let before = UsageLimitParsers.codexWindows(readings, now: Self.codexReset.addingTimeInterval(-3600))
    #expect(before.map(\.id) == ["codex:codex:primary"])
    #expect(before.first?.percentUsed == 21)
    #expect(before.first?.windowMinutes == 10080)
    #expect(before.first?.resetsAt == Self.codexReset)
    #expect(before.first?.plan == "pro")
    #expect(before.first?.model == nil)
    // After the reset the old number says nothing about the new window: percent is nil while resetsAt stays so
    // clients can show "Reset" with the reset time instead of "Unknown".
    let after = UsageLimitParsers.codexWindows(readings, now: Self.codexReset.addingTimeInterval(1))
    #expect(after.first?.percentUsed == nil)
    #expect(after.first?.resetsAt == Self.codexReset)
    #expect(after.first?.observation(at: Self.codexReset.addingTimeInterval(1)) == .reset)
  }

  @Test func theNewestCodexEventWinsAndBothWindowsAndPerModelLimitsAreRead() {
    let lines = [
      Self.codexLine("2026-11-28T08:00:00Z", id: "codex", name: nil, primary: 10, secondary: 50),
      Self.codexLine("2026-11-28T09:00:00Z", id: "codex", name: nil, primary: 12, secondary: 55),
      Self.codexLine("2026-11-28T09:30:00Z", id: "codex_other", name: "GPT-Next", primary: 3, secondary: nil),
      #"{"type":"event_msg","payload":{"type":"token_count","rate_limits":null}}"#,
      "not json",
    ].joined(separator: "\n")
    let readings = UsageLimitParsers.codexReadings(Data(lines.utf8))
    let windows = UsageLimitParsers.codexWindows(readings, now: Date(timeIntervalSince1970: 1_795_800_000))
    #expect(windows.map(\.id) == ["codex:codex:primary", "codex:codex:secondary", "codex:codex_other:primary"])
    #expect(windows.map(\.percentUsed) == [12, 55, 3])
    #expect(windows.map(\.windowMinutes) == [300, 10080, 300])
    #expect(windows[2].model == "GPT-Next")
  }

  // MARK: Claude

  @Test func aFreshClaudeCacheGivesEveryBucketInLimits() throws {
    let data = try Fixture.data("real/claude/claude-usage-cache.json")
    let windows = UsageLimitParsers.claudeWindows(data, now: Self.claudeFetched.addingTimeInterval(30 * 60))
    #expect(windows.map(\.id) == ["claude:weekly_all", "claude:weekly_scoped:Fable"])
    #expect(windows.map(\.percentUsed) == [37, 7])
    #expect(windows.map(\.windowMinutes) == [10080, 10080])
    #expect(windows.map(\.model) == [nil, "Fable"])
    let reset = try #require(ISODate.parse("2026-12-03T03:00:00Z"))
    #expect(windows.allSatisfy { abs(($0.resetsAt ?? .distantPast).timeIntervalSince(reset)) < 1 })
    #expect(windows.allSatisfy { $0.capturedAt == Self.claudeFetched })
  }

  @Test func aClaudeCacheAnHourOldIsUnknown() throws {
    let data = try Fixture.data("real/claude/claude-usage-cache.json")
    let windows = UsageLimitParsers.claudeWindows(data, now: Self.claudeFetched.addingTimeInterval(3600))
    #expect(windows.map(\.id) == ["claude:weekly_all", "claude:weekly_scoped:Fable"])
    #expect(windows.allSatisfy { $0.percentUsed == nil && $0.resetsAt != nil })
  }

  @Test func aBucketPastItsResetIsUnknownEvenInAFreshCache() {
    let fetched = 1_800_000_000_000
    let json = """
    {"cachedUsageUtilization":{"fetchedAtMs":\(fetched),"utilization":{"limits":[
      {"kind":"session","group":"session","percent":88,"resets_at":"2027-01-15T07:00:00Z","scope":null},
      {"kind":"weekly_all","group":"weekly","percent":40,"resets_at":"2027-01-20T07:00:00+00:00","scope":null}
    ]}}}
    """
    // 2027-01-15T08:00:00Z: ten minutes after the fetch, an hour after the session bucket reset.
    let now = Date(timeIntervalSince1970: Double(fetched) / 1000 + 600)
    let windows = UsageLimitParsers.claudeWindows(Data(json.utf8), now: now)
    #expect(windows.map(\.id) == ["claude:session", "claude:weekly_all"])
    #expect(windows.map(\.windowMinutes) == [300, 10080])
    #expect(windows[0].percentUsed == nil && windows[0].resetsAt != nil)
    #expect(windows[1].percentUsed == 40)
  }

  @Test func onlyLimitsIsReadNeverTheNamedKeys() {
    let json = """
    {"cachedUsageUtilization":{"fetchedAtMs":1800000000000,"utilization":{
      "five_hour":{"utilization":99,"resets_at":"2027-01-16T00:00:00Z"},"limits":[]}}}
    """
    let windows = UsageLimitParsers.claudeWindows(Data(json.utf8), now: Date(timeIntervalSince1970: 1_800_000_060))
    #expect(windows == [UsageLimitParsers.claudeUnknown])
  }

  @Test(arguments: [#"{}"#, #"{"cachedUsageUtilization":null}"#, "not json", #"{"cachedUsageUtilization":{}}"#])
  func noCacheIsOneUnknownRow(json: String) {
    #expect(UsageLimitParsers.claudeWindows(Data(json.utf8), now: Date()) == [UsageLimitParsers.claudeUnknown])
  }

  @Test func percentIsClampedAndTheListCapped() {
    let bucket = #"{"kind":"weekly_all","group":"weekly","percent":150,"resets_at":"2027-01-20T07:00:00Z"}"#
    let json = #"{"cachedUsageUtilization":{"fetchedAtMs":1800000000000,"utilization":{"limits":["#
      + Array(repeating: bucket, count: 100).joined(separator: ",") + "]}}}"
    let windows = UsageLimitParsers.claudeWindows(Data(json.utf8), now: Date(timeIntervalSince1970: 1_800_000_060))
    #expect(windows.count == UsageLimitParsers.maxWindowsPerAgent)
    #expect(windows.first?.percentUsed == 100)
  }

  // MARK: Helpers

  static func codexLine(_ time: String, id: String, name: String?, primary: Double, secondary: Double?) -> String {
    let name = name.map { "\"\($0)\"" } ?? "null"
    let second = secondary.map { #"{"used_percent":\#($0),"window_minutes":10080,"resets_at":1796011335}"# } ?? "null"
    return #"{"timestamp":"\#(time)","type":"event_msg","payload":{"type":"token_count","rate_limits":"#
      + #"{"limit_id":"\#(id)","limit_name":\#(name),"primary":{"used_percent":\#(primary),"window_minutes":300,"#
      + #""resets_at":1795810000},"secondary":\#(second),"plan_type":"pro"}}}"#
  }
}
