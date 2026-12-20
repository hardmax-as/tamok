import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// Gemini plan quotas on the client (TAM-239): sanitizer bounds and multi-host merging.
@Suite(.timeLimit(.minutes(5)))
struct GeminiUsageLimitsClientTests {
  static let now = Date(timeIntervalSince1970: 1_800_000_000)

  @Test func sanitizerPreservesGeminiWindowsAndDropsOutOfRangePercentages() {
    let valid5h = UsageWindow(
      id: "gemini:5h", agent: "gemini", windowMinutes: 300, percentUsed: 27,
      resetsAt: Self.now.addingTimeInterval(3 * 3600)
    )
    let invalidWeekly = UsageWindow(
      id: "gemini:weekly", agent: "gemini", windowMinutes: 10080, percentUsed: 105,
      resetsAt: Self.now.addingTimeInterval(6 * 86400)
    )
    let sanitized = UsageLimitsSanitizer.sanitized(UsageLimits(windows: [valid5h, invalidWeekly], asOf: Self.now))
    #expect(sanitized.windows.map(\.id) == ["gemini:5h", "gemini:weekly"])
    #expect(sanitized.windows.map(\.percentUsed) == [27, nil])
  }

  @Test func mergesSameGeminiAccountAcrossMachinesAndKeepsDistinctAccountsSeparate() {
    let reset = Self.now.addingTimeInterval(3 * 3600)
    let laptop = UsageLimits(
      windows: [
        UsageWindow(id: "gemini:5h", agent: "gemini", windowMinutes: 300, percentUsed: 24, resetsAt: reset),
        UsageWindow(
          id: "gemini:weekly", agent: "gemini", windowMinutes: 10080, percentUsed: 7,
          resetsAt: Self.now.addingTimeInterval(6 * 86400)
        ),
      ],
      asOf: Self.now.addingTimeInterval(-60)
    )
    let mini = UsageLimits(
      windows: [
        UsageWindow(
          id: "gemini:antigravity:5h", agent: "gemini", windowMinutes: 300, percentUsed: 27,
          resetsAt: reset.addingTimeInterval(30)
        ),
      ],
      asOf: Self.now.addingTimeInterval(-10)
    )
    let merged = UsageLimitsMerge.merged([laptop, mini], now: Self.now)
    #expect(merged?.windows.map(\.windowMinutes) == [300, 10080])
    #expect(merged?.windows.map(\.percentUsed) == [27, 7])

    let secondAccount = UsageLimits(
      windows: [
        UsageWindow(
          id: "gemini:5h", agent: "gemini", windowMinutes: 300, percentUsed: 11,
          resetsAt: reset.addingTimeInterval(2 * 3600)
        ),
      ],
      asOf: Self.now
    )
    let both = UsageLimitsMerge.merged([laptop, secondAccount], now: Self.now)
    #expect(both?.windows.filter { $0.agent == "gemini" && $0.windowMinutes == 300 }.map(\.id) == [
      "gemini:5h",
      "gemini:5h#2",
    ])
  }
}
