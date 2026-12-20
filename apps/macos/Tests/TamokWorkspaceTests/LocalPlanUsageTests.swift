import Foundation
import Synchronization
import TamokProtocol
@testable import TamokWorkspace
import Testing

struct LocalPlanUsageTests {
  private static func samplePayload(now: Date) -> Data {
    let claudeAt = (now.timeIntervalSince1970 - 120) * 1000
    let claudeReset = (now.timeIntervalSince1970 + 300_000) * 1000
    let codexAt = (now.timeIntervalSince1970 - 60) * 1000
    let codexReset = (now.timeIntervalSince1970 + 70000) * 1000
    let geminiReset = (now.timeIntervalSince1970 + 320_000) * 1000
    return Data("""
    {"sources":[
      {"tool":"claude_code","availability":"observed","windows":[
        {"limitId":"","limitName":null,"planType":null,"windowMinutes":10080,
         "latestPercent":13,"latestObservedAt":\(claudeAt),"resetsAt":\(claudeReset)}
      ]},
      {"tool":"codex","availability":"observed","windows":[
        {"limitId":"codex","limitName":null,"planType":"pro","windowMinutes":10080,
         "latestPercent":86,"latestObservedAt":\(codexAt),"resetsAt":\(codexReset)}
      ]},
      {"tool":"antigravity","availability":"observed","windows":[
        {"limitId":"gemini","limitName":"Gemini Models","planType":null,"windowMinutes":10080,
         "latestPercent":11,"latestObservedAt":\(codexAt),"resetsAt":\(geminiReset)}
      ]}
    ]}
    """.utf8)
  }

  @Test func mergesLiveLoopbackPlanUsageOverExpiredClaudeAndAddsGemini() throws {
    let now = Date(timeIntervalSince1970: 1_797_166_000)
    let staleClaude = UsageWindow(
      id: "claude:weekly_all", agent: "claude", windowMinutes: 10080,
      percentUsed: nil, resetsAt: now.addingTimeInterval(-3 * 86400), capturedAt: now.addingTimeInterval(-4 * 86400)
    )
    let olderCodex = UsageWindow(
      id: "codex:codex:secondary", agent: "codex", windowMinutes: 10080,
      percentUsed: 85, resetsAt: now.addingTimeInterval(70000), plan: "pro", capturedAt: now.addingTimeInterval(-600)
    )

    let live = LocalPlanUsageReader.parse(Self.samplePayload(now: now), now: now)
    let merged = LocalPlanUsageReader.merge(live: live, into: [staleClaude, olderCodex], at: now)

    let claude = try #require(merged.first { $0.agent == "claude" })
    let codex = try #require(merged.first { $0.agent == "codex" })
    let gemini = try #require(merged.first { $0.agent == "gemini" })
    #expect(claude.observation(at: now) == .current(13))
    #expect(codex.observation(at: now) == .current(86))
    #expect(gemini.observation(at: now) == .current(11))
  }

  @Test func storeShowsLiveLoopbackProvidersImmediatelyWithoutWaitingForAgy() async throws {
    let now = Date(timeIntervalSince1970: 1_797_166_000)
    let temp = FileManager.default.temporaryDirectory.appending(path: "plan-usage-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temp) }

    let config = LocalUsageMetricsReader.Configuration(homeDirectory: temp, environment: [:])
    let reader = LocalUsageMetricsReader(
      configuration: config,
      runCommand: { _, _, _ in nil },
      isExecutable: { _ in false },
      fetchPlanUsage: { at in
        [
          UsageWindow(
            id: "claude:weekly_all", agent: "claude", windowMinutes: 10080,
            percentUsed: 13, resetsAt: at.addingTimeInterval(300_000), capturedAt: at
          ),
          UsageWindow(
            id: "gemini:weekly", agent: "gemini", windowMinutes: 10080,
            percentUsed: 11, resetsAt: at.addingTimeInterval(320_000), capturedAt: at
          ),
        ]
      }
    )
    let store = LocalUsageMetricsStore(reader: reader, minimumAutomaticInterval: 60, geminiInterval: 300)
    await store.refreshIfDue(now: now)

    let usage = WorkspaceUsage(limits: store.limits, now: now)
    #expect(usage.statusBarProviders.map(\.provider.name) == ["Claude", "Gemini"])
    #expect(usage.providers.first { $0.provider.name == "Claude" }?.observation == .current(13))
    #expect(usage.providers.first { $0.provider.name == "Gemini" }?.observation == .current(11))
  }

  @Test func localCommandAcceptsValidPostEOFOutputWhenAllowed() {
    let output = LocalCommand.read(
      "/bin/sh",
      ["-c", "printf '{\"status\":\"SUCCESS\"}' ; exec >&- ; sleep 3"],
      timeout: .milliseconds(500),
      allowPostEOFExitTimeout: true
    )
    #expect(output == Data("{\"status\":\"SUCCESS\"}".utf8))
  }

  private nonisolated static func sampleResilienceWindows(at: Date) -> [UsageWindow] {
    var geminiLastKnown = UsageWindow(
      id: "gemini:weekly", agent: "gemini", windowMinutes: 10080,
      percentUsed: nil, resetsAt: at.addingTimeInterval(4 * 86400),
      capturedAt: at.addingTimeInterval(-21 * 3600)
    )
    geminiLastKnown.lastKnownPercent = 1
    return [
      UsageWindow(
        id: "claude:weekly_all", agent: "claude", windowMinutes: 10080,
        percentUsed: 12, resetsAt: at.addingTimeInterval(300_000), capturedAt: at.addingTimeInterval(-60)
      ),
      UsageWindow(
        id: "codex:codex:10080", agent: "codex", windowMinutes: 10080,
        percentUsed: nil, resetsAt: at.addingTimeInterval(-3600), capturedAt: at.addingTimeInterval(-7200)
      ),
      geminiLastKnown,
    ]
  }

  @Test func transientLoopbackFailurePreservesPreviouslyKnownClaudeAndGemini() async throws {
    let now = Date(timeIntervalSince1970: 1_797_166_000)
    let temp = FileManager.default.temporaryDirectory.appending(path: "plan-usage-resilience-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temp) }

    try Data("{}".utf8).write(to: temp.appending(path: ".claude.json"))
    let failLoopback = Mutex(false)
    let manualRefreshTriggers = Mutex(0)
    let agyCalls = Mutex(0)
    let reader = LocalUsageMetricsReader(
      configuration: .init(agyExecutablePath: "/fake/agy", homeDirectory: temp, environment: [:]),
      runCommand: { _, _, _ in agyCalls.withLock { $0 += 1 }; return nil },
      isExecutable: { $0 == "/fake/agy" },
      fetchPlanUsage: { at in failLoopback.withLock { $0 } ? nil : Self.sampleResilienceWindows(at: at) },
      triggerPlanUsageRefresh: { _ in manualRefreshTriggers.withLock { $0 += 1 } }
    )

    let store = LocalUsageMetricsStore(reader: reader, minimumAutomaticInterval: 60, geminiInterval: 300)
    await store.refreshIfDue(now: now)
    let initial = WorkspaceUsage(limits: store.limits, now: now)
    #expect(initial.statusBarProviders.map(\.provider.name) == ["Claude", "Codex", "Gemini"])
    #expect(initial.statusBarProviders[0].observation == .current(12))
    #expect(initial.statusBarProviders[1].observation == .reset)
    #expect(initial.statusBarProviders[2].value(locale: Locale(identifier: "en_US")) == "Last 1%")
    #expect(agyCalls.withLock { $0 } == 1)

    // Automatic poll 70 s later backs off agy after the failure instead of retrying every minute.
    await store.refreshIfDue(now: now.addingTimeInterval(70))
    #expect(agyCalls.withLock { $0 } == 1 && manualRefreshTriggers.withLock { $0 } == 0)

    // Manual Refresh where loopback times out (`nil`) and agy fails still keeps Claude & Gemini intact.
    failLoopback.withLock { $0 = true }
    await store.refreshNow(now: now.addingTimeInterval(90))
    #expect(manualRefreshTriggers.withLock { $0 } == 1 && agyCalls.withLock { $0 } == 2)

    let afterFailure = WorkspaceUsage(limits: store.limits, now: now.addingTimeInterval(90))
    #expect(afterFailure.statusBarProviders.map(\.provider.name) == ["Claude", "Codex", "Gemini"])
    #expect(afterFailure.statusBarProviders[0].observation == .current(12))
    #expect(afterFailure.statusBarProviders[1].observation == .reset)
    #expect(afterFailure.statusBarProviders[2].value(locale: Locale(identifier: "en_US")) == "Last 1%")
  }
}
