import Foundation
@testable import TamokProtocol
import Testing

/// Gemini plan quotas (TAM-239): golden wire fixture with Claude, Codex and Gemini 5h/weekly windows,
/// plus account-window matching across native CLI and Njunis readings.
@Suite(.timeLimit(.minutes(5)))
struct GeminiUsageLimitsFixtureTests {
  static let sampleDate = GoldenFixtureTests.sampleDate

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
        id: "codex:codex:primary",
        agent: "codex",
        windowMinutes: 10080,
        percentUsed: 21,
        resetsAt: sampleDate.addingTimeInterval(2 * 86400),
        plan: "pro",
        capturedAt: sampleDate.addingTimeInterval(-3600)
      ),
      UsageWindow(
        id: "gemini:5h",
        agent: "gemini",
        windowMinutes: 300,
        percentUsed: 27,
        resetsAt: sampleDate.addingTimeInterval(3 * 3600),
        capturedAt: sampleDate.addingTimeInterval(-300)
      ),
      UsageWindow(
        id: "gemini:weekly",
        agent: "gemini",
        windowMinutes: 10080,
        percentUsed: 7,
        resetsAt: sampleDate.addingTimeInterval(6 * 86400 + 22 * 3600),
        capturedAt: sampleDate.addingTimeInterval(-300)
      ),
    ],
    asOf: sampleDate
  ))

  @Test func geminiUsageLimitsFrameMatchesGoldenFile() throws {
    let url = GoldenFixtureTests.fixtures.appending(path: "server-usage-limits-gemini.v1.json")
    let encoded = try WireCoding.encoder().encode(Self.limits)
    let golden = try Data(contentsOf: url)
    #expect(try WireCoding.decoder().decode(ServerFrame.self, from: golden) == Self.limits)
    #expect(encoded == golden)
    #expect(Self.limits.seq == nil)
  }

  @Test func geminiAccountWindowMatchesAcrossSourcesAndDistinguishesSeparateAccounts() {
    let reset = Self.sampleDate.addingTimeInterval(3 * 3600)
    let native = UsageWindow(id: "gemini:5h", agent: "gemini", windowMinutes: 300, percentUsed: 27, resetsAt: reset)
    let njunis = UsageWindow(
      id: "gemini:antigravity:5h", agent: "gemini", windowMinutes: 300, percentUsed: 29,
      resetsAt: reset.addingTimeInterval(60)
    )
    let otherAccount = UsageWindow(
      id: "gemini:5h", agent: "gemini", windowMinutes: 300, percentUsed: 10,
      resetsAt: reset.addingTimeInterval(3600)
    )
    let weekly = UsageWindow(
      id: "gemini:weekly", agent: "gemini", windowMinutes: 10080, percentUsed: 7,
      resetsAt: Self.sampleDate.addingTimeInterval(6 * 86400)
    )
    #expect(native.matchesAccountWindow(njunis, now: Self.sampleDate))
    #expect(!native.matchesAccountWindow(otherAccount, now: Self.sampleDate))
    #expect(!native.matchesAccountWindow(weekly, now: Self.sampleDate))
  }
}
