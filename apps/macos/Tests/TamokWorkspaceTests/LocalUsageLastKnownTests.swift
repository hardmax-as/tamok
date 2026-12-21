import Foundation
import Synchronization
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// The status bar must not flash "Unknown" for Claude or Gemini while the first usage probe of a launch is still
/// running: it shows the last known reading, marked as such, and keeps "Unknown" for a probe that answered without one.
@MainActor
@Suite(.timeLimit(.minutes(2)))
struct LocalUsageLastKnownTests {
  private let english = Locale(identifier: "en_US")

  private func makeDefaults() throws -> (UserDefaults, String) {
    let suite = "local.tamok.test.usage-last-known.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    return (defaults, suite)
  }

  private func makeHome() throws -> URL {
    let home = FileManager.default.temporaryDirectory.appending(path: "usage-last-known-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    return home
  }

  private nonisolated static func liveWindows(at now: Date) -> [UsageWindow] {
    [
      UsageWindow(
        id: "claude:weekly_all", agent: "claude", windowMinutes: 10080,
        percentUsed: 42, resetsAt: now.addingTimeInterval(4 * 86400), capturedAt: now
      ),
      UsageWindow(
        id: "gemini:weekly", agent: "gemini", windowMinutes: 10080,
        percentUsed: 11, resetsAt: now.addingTimeInterval(3 * 86400), capturedAt: now
      ),
    ]
  }

  private func reader(
    home: URL,
    fetchPlanUsage: @escaping @Sendable (Date) async -> [UsageWindow]?
  ) -> LocalUsageMetricsReader {
    LocalUsageMetricsReader(
      configuration: .init(homeDirectory: home, environment: [:]),
      runCommand: { _, _, _ in nil },
      isExecutable: { _ in false },
      fetchPlanUsage: fetchPlanUsage,
      triggerPlanUsageRefresh: { _ in }
    )
  }

  @Test func relaunchShowsTheLastKnownReadingWhileTheFirstProbeRuns() async throws {
    let (defaults, suite) = try makeDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(at: home) }
    let now = Date(timeIntervalSince1970: 1_797_166_000)

    let first = LocalUsageMetricsStore(
      reader: reader(home: home) { Self.liveWindows(at: $0) }, lastKnownDefaults: defaults
    )
    await first.refreshIfDue(now: now)
    let observed: [UsageWindow.Observation] = WorkspaceUsage(limits: first.limits, now: now).statusBarProviders
      .map(\.observation)
    #expect(observed == [.current(42), .current(11)])

    // The next launch: the probe hangs until released, then fails.
    let (gate, release) = AsyncStream<Void>.makeStream()
    let relaunch = LocalUsageMetricsStore(
      reader: reader(home: home) { _ in
        for await _ in gate {
          break
        }
        return nil
      },
      lastKnownDefaults: defaults
    )
    let later = now.addingTimeInterval(2 * 3600)
    let refresh = Task { await relaunch.refreshIfDue(now: later) }
    for _ in 0 ..< 1000 where !relaunch.refreshing {
      await Task.yield()
    }
    #expect(relaunch.refreshing && relaunch.firstProbePending)
    let whileProbing = WorkspaceUsage(limits: relaunch.limits, now: later).statusBarProviders
    #expect(whileProbing.map(\.provider.name) == ["Claude", "Gemini"])
    #expect(whileProbing.map { $0.value(locale: english) } == ["Last 42%", "Last 11%"])

    release.yield()
    release.finish()
    await refresh.value
    #expect(!relaunch.firstProbePending)
    let afterFailure = WorkspaceUsage(limits: relaunch.limits, now: later).statusBarProviders
    #expect(afterFailure.map { $0.value(locale: english) } == ["Last 42%", "Last 11%"])
  }

  @Test func aProbeThatAnswersWithoutAReadingKeepsTheLastKnownValueForTheOpenPeriod() async throws {
    let (defaults, suite) = try makeDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(at: home) }
    let now = Date(timeIntervalSince1970: 1_797_166_000)
    let answers = Mutex(true)
    let store = LocalUsageMetricsStore(
      reader: reader(home: home) { at in answers.withLock { $0 } ? Self.liveWindows(at: at) : [] },
      lastKnownDefaults: defaults
    )
    await store.refreshIfDue(now: now)
    answers.withLock { $0 = false }
    await store.refreshNow(now: now.addingTimeInterval(90))
    let usage = WorkspaceUsage(limits: store.limits, now: now.addingTimeInterval(90)).statusBarProviders
    #expect(usage.map(\.provider.name) == ["Claude", "Gemini"])
    #expect(usage.allSatisfy { $0.observation.percent != nil }, "\(usage.map(\.observation))")
  }

  @Test func expiredOrDamagedLastKnownReadingsAreNotRestored() async throws {
    let (defaults, suite) = try makeDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(at: home) }
    let now = Date(timeIntervalSince1970: 1_797_166_000)

    let first = LocalUsageMetricsStore(
      reader: reader(home: home) { Self.liveWindows(at: $0) }, lastKnownDefaults: defaults
    )
    await first.refreshIfDue(now: now)

    // Both windows have reset five days later, so nothing old is worth showing.
    let expired = LocalUsageMetricsStore(reader: reader(home: home) { _ in [] }, lastKnownDefaults: defaults)
    await expired.refreshIfDue(now: now.addingTimeInterval(5 * 86400))
    #expect(expired.limits == nil)

    defaults.set(Data("not json".utf8), forKey: LocalUsageLastKnown.key)
    let damaged = LocalUsageMetricsStore(reader: reader(home: home) { _ in [] }, lastKnownDefaults: defaults)
    await damaged.refreshIfDue(now: now)
    #expect(damaged.limits == nil)
  }

  @Test func unknownReadsAsLoadingWhileAProbeRunsAndAsUnknownOnlyAfterwards() {
    let now = Date(timeIntervalSince1970: 1_797_166_000)
    let unknown = UsageWindow(
      id: "claude:unknown",
      agent: "claude",
      windowMinutes: nil,
      percentUsed: nil,
      resetsAt: nil
    )
    let reading = WorkspaceUsage.Reading(window: unknown, observation: unknown.observation(at: now))
    #expect(reading.statusValue(locale: english, firstProbePending: true) == "…")
    #expect(reading.statusValue(locale: english, firstProbePending: false) == "Unknown")

    let known = UsageWindow(
      id: "claude:weekly_all", agent: "claude", windowMinutes: 10080,
      percentUsed: 42, resetsAt: now.addingTimeInterval(86400), capturedAt: now
    )
    let current = WorkspaceUsage.Reading(window: known, observation: known.observation(at: now))
    #expect(current.statusValue(locale: english, firstProbePending: true) == "42%")
  }

  // MARK: - Filling gaps without bringing back stale values

  private func window(
    _ id: String, _ agent: String, percent: Double?, resets: TimeInterval, captured: TimeInterval = -60,
    at now: Date
  ) -> UsageWindow {
    UsageWindow(
      id: id, agent: agent, windowMinutes: 10080, percentUsed: percent,
      resetsAt: now.addingTimeInterval(resets), capturedAt: now.addingTimeInterval(captured)
    )
  }

  @Test func aSwitchedAccountsFreshWindowWinsWithoutASecondPill() {
    let now = Date(timeIntervalSince1970: 1_797_166_000)
    let old = window("claude:weekly_all", "claude", percent: 80, resets: 2 * 86400, at: now)
    let fresh = window("claude:weekly_all", "claude", percent: 5, resets: 6 * 86400, captured: 0, at: now)
    let filled = LocalUsageLastKnown.filling([fresh], from: [old], at: now)
    #expect(filled.map(\.id) == ["claude:weekly_all"])
    #expect(filled.first?.observation(at: now) == .current(5))
  }

  @Test func anEarlyResetIsNotOverwrittenByTheOldValue() {
    let now = Date(timeIntervalSince1970: 1_797_166_000)
    let old = window("codex:codex:10080", "codex", percent: 95, resets: 3 * 86400, at: now)
    let reset = window("codex:codex:10080", "codex", percent: nil, resets: -60, captured: 0, at: now)
    let filled = LocalUsageLastKnown.filling([reset], from: [old], at: now)
    #expect(filled.map { $0.observation(at: now) } == [.reset])
  }

  @Test func aKeptValueIsMarkedLastKnownAndUnknownGivesWayToIt() {
    let now = Date(timeIntervalSince1970: 1_797_166_000)
    let codex = window("codex:codex:10080", "codex", percent: 90, resets: 3 * 86400, at: now)
    let claude = window("claude:weekly_all", "claude", percent: 42, resets: 3 * 86400, at: now)
    let filled = LocalUsageLastKnown.filling([LocalUsageMetricsParsers.claudeUnknown], from: [codex, claude], at: now)
    #expect(filled.map(\.id) == ["claude:weekly_all", "codex:codex:10080"])
    #expect(filled.map { $0.observation(at: now).percent } == [42, 90])
    #expect(filled.allSatisfy {
      if case .lastKnown = $0.observation(at: now) {
        true
      } else {
        false
      }
    })
  }

  @Test func aMergesSecondCopyIsNeverKeptOrSaved() throws {
    let (defaults, suite) = try makeDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    let now = Date(timeIntervalSince1970: 1_797_166_000)
    let copy = window("claude:weekly_all#2", "claude", percent: 40, resets: 3 * 86400, at: now)
    #expect(LocalUsageLastKnown.filling([], from: [copy], at: now).isEmpty)
    let store = LocalUsageLastKnown(defaults: defaults)
    store.save([copy], now: now)
    #expect(store.restore(now: now) == nil)
  }

  @Test func aSameIdWindowOfAnotherPeriodKeepsItsFreshReset() {
    let now = Date(timeIntervalSince1970: 1_797_166_000)
    let old = window("codex:codex:10080", "codex", percent: 95, resets: 2 * 86400, at: now)
    let other = window("codex:codex:10080", "codex", percent: nil, resets: 6 * 86400, captured: 0, at: now)
    let filled = LocalUsageLastKnown.filling([other], from: [old], at: now)
    #expect(filled == [other])
  }

  @Test func codexAndGeminiReadingsOlderThanADayAreNotKept() {
    let now = Date(timeIntervalSince1970: 1_797_166_000)
    let gemini = window("gemini:weekly", "gemini", percent: 11, resets: 4 * 86400, captured: -3 * 86400, at: now)
    let claude = window("claude:weekly_all", "claude", percent: 42, resets: 4 * 86400, captured: -3 * 86400, at: now)
    #expect(LocalUsageLastKnown.filling([], from: [gemini, claude], at: now).map(\.id) == ["claude:weekly_all"])
  }

  /// A timed-out loopback brings earlier windows back; one the fresh read already has must not appear twice, also
  /// when the earlier one is a last known reading from a previous launch.
  @Test func aLoopbackTimeoutNeverAddsASecondCopyOfAFreshWindow() async throws {
    let (defaults, suite) = try makeDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(at: home) }
    let now = Date(timeIntervalSince1970: 1_797_166_000)
    let first = LocalUsageMetricsStore(
      reader: reader(home: home) { Self.liveWindows(at: $0) }, lastKnownDefaults: defaults
    )
    await first.refreshIfDue(now: now)

    // Next launch: the loopback times out, and Claude Code's own cache names the same weekly window without a
    // reset, so it has no value.
    let later = now.addingTimeInterval(3600)
    let cache = #"{"cachedUsageUtilization":{"fetchedAtMs":\#(Int(later.timeIntervalSince1970 * 1000)),"#
      + #""utilization":{"limits":[{"kind":"weekly_all","group":"weekly","percent":40}]}}}"#
    try Data(cache.utf8).write(to: home.appending(path: ".claude.json"))
    let relaunch = LocalUsageMetricsStore(reader: reader(home: home) { _ in nil }, lastKnownDefaults: defaults)
    await relaunch.refreshIfDue(now: later)
    let ids = relaunch.limits?.windows.map(\.id) ?? []
    #expect(!ids.contains { $0.contains("#") }, "\(ids)")
    #expect(ids.filter { $0 == "claude:weekly_all" }.count == 1, "\(ids)")
    let claude = WorkspaceUsage(limits: relaunch.limits, now: later).statusBarProviders.first
    #expect(claude?.value(locale: english) == "Last 42%")
  }
}
