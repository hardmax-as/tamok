import Foundation
import TamokProtocol

// MARK: - Side streams: today stats (TAM-49) and usage limits (TAM-45)

extension ClientConnection {
  /// Every side stream after the snapshot: earnings and host status, today's figures and usage limits, the repo
  /// catalog, and session resources when the hello asked for them (TAM-137). Returns one cleanup for all of them.
  func forwardAllSideStreams(_ hello: Hello) async -> () async -> Void {
    let stopEarningsAndStatus = await forwardSideStreams()
    if sizeEnabled {
      outbox.yield(.sizeEpoch(id))
    }
    let stopTodayAndLimits = await forwardTodayAndLimits()
    let stopRepos = await forwardRepos()
    let stopResources = hello.wantsResources == true ? await forwardResources() : {}
    await connectGroups(version: hello.groupsVersion)
    return { [groups = server.groups, id] in
      await groups.disconnect(id)
      await stopResources()
      await stopRepos()
      await stopTodayAndLimits()
      await stopEarningsAndStatus()
    }
  }

  /// After the snapshot: today's figures and the usage limits (each only when the host has them), then
  /// every change. Returns the cleanup.
  func forwardTodayAndLimits() async -> () async -> Void {
    let server = server
    let today = await server.today?.subscribe()
    if let current = today?.current {
      outbox.yield(.todayStats(current))
    }
    let todayForwarder = today.map { today in
      Task { [outbox] in
        for await value in today.stream {
          outbox.yield(.todayStats(value))
        }
      }
    }
    let limits = await server.limits?.subscribe()
    if let current = limits?.current {
      outbox.yield(.usageLimits(current))
    }
    let limitsForwarder = limits.map { limits in
      Task { [outbox] in
        for await value in limits.stream {
          outbox.yield(.usageLimits(value))
        }
      }
    }
    return {
      todayForwarder?.cancel()
      limitsForwarder?.cancel()
      if let today {
        await server.today?.unsubscribe(today.id)
      }
      if let limits {
        await server.limits?.unsubscribe(limits.id)
      }
    }
  }
}

// MARK: - Fixture mode

public extension FixtureDemo {
  /// Invented usage for `serve --fixtures`: a Claude weekly window, a per-model one, an unknown 5-hour
  /// window, and a Codex weekly window.
  static func usageLimits(now: Date) -> UsageLimits {
    let week = now.addingTimeInterval(4 * 86400 + 20 * 3600)
    return UsageLimits(
      windows: [
        UsageWindow(
          id: "claude:weekly_all", agent: "claude", windowMinutes: 10080, percentUsed: 37, resetsAt: week,
          capturedAt: now
        ),
        UsageWindow(
          id: "claude:weekly_scoped:Fable", agent: "claude", windowMinutes: 10080, model: "Fable",
          percentUsed: 7, resetsAt: week, capturedAt: now
        ),
        UsageWindow(id: "claude:session", agent: "claude", windowMinutes: 300, percentUsed: nil, resetsAt: nil),
        UsageWindow(
          id: "codex:codex:primary", agent: "codex", windowMinutes: 10080, percentUsed: 84,
          resetsAt: now.addingTimeInterval(2 * 86400 + 3 * 3600), plan: "pro", capturedAt: now
        ),
      ],
      asOf: now
    )
  }
}
