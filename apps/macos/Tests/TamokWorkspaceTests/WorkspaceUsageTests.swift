import Foundation
import Observation
import Synchronization
import TamokProtocol
@testable import TamokWorkspace
import Testing

@Suite(.timeLimit(.minutes(5)))
struct WorkspaceUsageTests {
  static let now = Date(timeIntervalSince1970: 1_800_000_000)

  static func window(
    _ agent: String, _ value: Double?, id: String? = nil, minutes: Int = 300
  ) -> UsageWindow {
    UsageWindow(
      id: id ?? agent, agent: agent, windowMinutes: minutes, percentUsed: value,
      resetsAt: now.addingTimeInterval(3600), capturedAt: now
    )
  }

  @Test(arguments: [80.0, 80.1, 95.0, 95.1])
  func onlyCurrentReadingsAboveTheThresholdAreAccented(percent: Double) throws {
    let limits = UsageLimits(windows: [Self.window("claude", percent)], asOf: Self.now)
    let reading = try #require(WorkspaceUsage(limits: limits, now: Self.now).providers.first)
    let expected: WorkspaceUsage.Level = switch percent {
    case 80: .normal
    case 80.1, 95: .warning
    default: .critical
    }
    #expect(reading.level == expected)
  }

  @Test func incomingFramesReplaceProviderReadingsAndClearedHostsDisappear() throws {
    let workspace = Workspace(fixtures: Workspace.fixtures)
    let first = try #require(workspace.hosts.first).store
    let second = try #require(workspace.hosts.last).store
    let now = Self.now
    let invalidated = Mutex(false)
    let initial = withObservationTracking { workspace.usage(at: now) } onChange: {
      invalidated.withLock { $0 = true }
    }
    #expect(initial.providers.isEmpty)
    let weekly = Self.window("claude", 91, id: "claude:week", minutes: 10080)
    first.apply(.usageLimits(UsageLimits(windows: [Self.window("claude", 20), weekly], asOf: now)))
    #expect(invalidated.withLock { $0 })
    second.apply(.usageLimits(UsageLimits(windows: [weekly, Self.window("codex", 13)], asOf: now)))
    let combined = workspace.usage(at: now)
    #expect(combined.windows.count == 3)
    #expect(combined.providers.map(\.provider.name) == ["Claude", "Codex"])
    #expect(combined.providers.first?.window == weekly)
    second.reset()
    first.apply(.usageLimits(UsageLimits(windows: [Self.window("claude", 96)], asOf: now)))
    #expect(workspace.usage(at: now).providers.map(\.level) == [.critical])
    first.apply(.usageLimits(UsageLimits(windows: [], asOf: now)))
    #expect(workspace.usage(at: now).providers.isEmpty)
  }

  @Test func aStaleReadingYieldsToCurrentUsageAndExpiresAtReset() throws {
    var old = Self.window("claude", 99, id: "weekly", minutes: 10080)
    old.capturedAt = Self.now.addingTimeInterval(-7200)
    let limits = UsageLimits(windows: [old, Self.window("claude", 10)], asOf: Self.now)
    let fresh = WorkspaceUsage(limits: limits, now: Self.now)
    #expect(fresh.providers.first?.window.percentUsed == 10)
    let reading = try #require(fresh.windows.first)
    #expect(reading.level == .normal)
    #expect(reading.value(locale: Locale(identifier: "en_US")) == "Last 99%")
    #expect(WorkspaceUsage(limits: limits, now: Self.now.addingTimeInterval(3600)).providers.isEmpty)
  }
}
