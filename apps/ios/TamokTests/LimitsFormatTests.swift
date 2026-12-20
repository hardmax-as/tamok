import Foundation
@testable import Tamok
import TamokProtocol
import Testing

/// TAM-45: how the Limits page writes a window. Unknown says "unknown", never 0.
@Suite(.timeLimit(.minutes(5)))
struct LimitsFormatTests {
  static let now = Date(timeIntervalSince1970: 1_795_858_200)

  static func window(
    _ percent: Double?,
    minutes: Int? = 10080,
    model: String? = nil,
    resetsIn: TimeInterval? = 4 * 86400 + 20 * 3600 + 120,
    agent: String = "claude"
  ) -> UsageWindow {
    UsageWindow(
      id: "w", agent: agent, windowMinutes: minutes, model: model, percentUsed: percent,
      resetsAt: resetsIn.map { now.addingTimeInterval($0) }
    )
  }

  @Test func aRowReadsAgentWindowPercentAndReset() {
    let window = Self.window(37.4, model: "Fable")
    #expect(LimitsFormat.title(window) == "Claude · weekly")
    #expect(LimitsFormat.detail(window) == "Fable")
    #expect(LimitsFormat.percent(window, now: Self.now) == "37 %")
    #expect(LimitsFormat.spoken(window, now: Self.now).hasPrefix("37 percent used, resets in 4 days"))
  }

  @Test func unknownIsNeverZero() {
    let window = Self.window(nil, minutes: 300, resetsIn: nil)
    #expect(LimitsFormat.title(window) == "Claude · 5-hour")
    #expect(LimitsFormat.percent(window, now: Self.now) == "unknown")
    #expect(LimitsFormat.spoken(window, now: Self.now) == "unknown")
    #expect(LimitsFormat.level(window, now: Self.now) == .normal)
  }

  @Test func aLastKnownReadingShowsItsAgeUntilTheWindowResets() {
    var window = Self.window(nil, resetsIn: 2 * 86400)
    window.lastKnownPercent = 83
    window.capturedAt = Self.now - 23 * 3600
    #expect(LimitsFormat.percent(window, now: Self.now) == "83 %")
    let age = LimitsFormat.observationAge(window, now: Self.now)
    #expect(age?.contains("23") == true)
    #expect(LimitsFormat.spoken(window, now: Self.now).contains(age ?? "missing age"))
    #expect(LimitsFormat.level(window, now: Self.now) == .normal)
    #expect(LimitsFormat.percent(window, now: Self.now + 2 * 86400) == "reset")
    window.resetsAt = nil
    #expect(LimitsFormat.percent(window, now: Self.now) == "unknown")
  }

  @Test func shortResetsAndPlansAndWarnings() {
    var codex = Self.window(84, agent: "codex")
    codex.plan = "pro"
    #expect(LimitsFormat.title(codex) == "Codex · weekly")
    #expect(LimitsFormat.detail(codex) == "pro plan")
    #expect(LimitsFormat.level(codex, now: Self.now) == .warning)
    #expect(LimitsFormat.windowName(nil) == "usage")
  }

  @Test func alertThresholdsAreStrict() {
    for (percent, level): (Double, LimitsFormat.Level) in [
      (80, .normal), (80.1, .warning), (95, .warning), (95.1, .critical),
    ] {
      #expect(LimitsFormat.level(Self.window(percent), now: Self.now) == level)
    }
  }

  @Test func highestCurrentWindowWinsForEachProvider() {
    var stale = Self.window(99)
    stale.capturedAt = Self.now - 7200
    let live = Self.window(87)
    let codex = Self.window(14, agent: "codex")
    #expect(LimitsFormat.representatives([codex, stale, Self.window(12), live], now: Self.now) == [live, codex])
  }
}
