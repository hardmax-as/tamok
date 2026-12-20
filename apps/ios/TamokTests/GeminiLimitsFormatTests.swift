import Foundation
@testable import Tamok
import TamokProtocol
import Testing

/// TAM-239: formatting and representative selection for Gemini 5-hour and weekly plan quotas.
@Suite(.timeLimit(.minutes(5)))
struct GeminiLimitsFormatTests {
  static let now = Date(timeIntervalSince1970: 1_796_722_200)

  @Test func formatsGeminiFiveHourAndWeeklyQuotas() {
    let fiveHour = UsageWindow(
      id: "gemini:5h", agent: "gemini", windowMinutes: 300, percentUsed: 26.543,
      resetsAt: Self.now.addingTimeInterval(3 * 3600)
    )
    let weekly = UsageWindow(
      id: "gemini:weekly", agent: "gemini", windowMinutes: 10080, percentUsed: 7.136,
      resetsAt: Self.now.addingTimeInterval(6 * 86400 + 22 * 3600)
    )
    #expect(LimitsFormat.agentName("gemini") == "Gemini")
    #expect(LimitsFormat.agentName("antigravity") == "Gemini")
    #expect(LimitsFormat.title(fiveHour) == "Gemini · 5-hour")
    #expect(LimitsFormat.title(weekly) == "Gemini · weekly")
    #expect(LimitsFormat.percent(fiveHour, now: Self.now) == "27 %")
    #expect(LimitsFormat.percent(weekly, now: Self.now) == "7 %")
  }

  @Test func representativePicksHighestGeminiWindowBesideClaudeAndCodex() {
    let claude = UsageWindow(
      id: "claude:weekly_all", agent: "claude", windowMinutes: 10080, percentUsed: 37,
      resetsAt: Self.now.addingTimeInterval(4 * 86400)
    )
    let codex = UsageWindow(
      id: "codex:codex:primary", agent: "codex", windowMinutes: 10080, percentUsed: 21,
      resetsAt: Self.now.addingTimeInterval(2 * 86400)
    )
    let gemini5h = UsageWindow(
      id: "gemini:5h", agent: "gemini", windowMinutes: 300, percentUsed: 27,
      resetsAt: Self.now.addingTimeInterval(3 * 3600)
    )
    let geminiWeekly = UsageWindow(
      id: "gemini:weekly", agent: "gemini", windowMinutes: 10080, percentUsed: 7,
      resetsAt: Self.now.addingTimeInterval(6 * 86400)
    )
    let reps = LimitsFormat.representatives([geminiWeekly, codex, gemini5h, claude], now: Self.now)
    #expect(reps.map(\.id) == ["claude:weekly_all", "codex:codex:primary", "gemini:5h"])
  }
}
