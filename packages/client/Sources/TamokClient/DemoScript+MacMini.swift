import Foundation
import TamokProtocol

/// Which simulated machine a `DemoHost` plays (TAM-55): the demo shows two, a laptop and a Mac mini that keeps
/// agents going while the laptop sleeps. Fictional names, repos and paths only.
public nonisolated enum DemoProfile: String, CaseIterable, Sendable {
  case laptop
  case macMini

  public var hostName: String {
    switch self {
    case .laptop: "Robin's MacBook Pro"
    case .macMini: "Mac mini"
    }
  }

  /// The id of the demo machine's `HostRecord`-like identity in the app (`HostSessionKey.hostId`).
  public var hostId: String {
    switch self {
    case .laptop: "demo-mbp"
    case .macMini: "demo-mini"
    }
  }
}

nonisolated extension DemoScript {
  init(sessions: [SessionSummary], transcripts: [String: [TranscriptEntry]]) {
    self.sessions = sessions
    self.transcripts = transcripts
  }

  /// The Mac mini: a backup check working in its own repo and a finished e2e run in the same `webshop` checkout path
  /// as the laptop, so the folder view merges that repo across both machines.
  static func macMini(now: Date) -> DemoScript {
    func ago(_ seconds: TimeInterval) -> Date {
      now.addingTimeInterval(-seconds)
    }
    let sessions = [
      SessionSummary(
        id: "mini-backup", title: "Check the nightly backups", agent: "codex", source: "tmux",
        cwd: "/Users/demo/dev/homelab", state: .working, statusSource: .heuristic, updatedAt: ago(20),
        repoRoot: "/Users/demo/dev/homelab", branch: "main", preview: "Listing restic snapshots",
        capabilities: readAndWrite
      ),
      SessionSummary(
        id: "mini-e2e", title: "Run the e2e suite overnight", agent: "claude", source: "zmx",
        cwd: "/Users/demo/dev/webshop", state: .done, statusSource: .hook, updatedAt: ago(1500),
        repoRoot: "/Users/demo/dev/webshop", branch: "test/e2e-nightly", preview: "All 212 e2e tests pass.",
        capabilities: everything
      ),
    ]
    let rows = sessions.map { session -> SessionSummary in
      let last: TimeInterval = session.id == "mini-backup" ? 20 : 1500
      return withRow(session, at: now, lastActivity: ago(last))
    }
    return DemoScript(sessions: rows, transcripts: macMiniTranscripts(now: now))
  }

  private static func macMiniTranscripts(now: Date) -> [String: [TranscriptEntry]] {
    func entry(_ id: String, _ role: TranscriptEntry.Role, _ text: String, tool: String? = nil, ago: TimeInterval)
      -> TranscriptEntry
    {
      TranscriptEntry(id: id, role: role, text: text, toolName: tool, timestamp: now.addingTimeInterval(-ago))
    }
    return [
      "mini-backup": [
        entry("b1", .user, "Check that last night's backups ran and are restorable.", ago: 300),
        entry("b2", .assistant, "I'll list the snapshots, then restore one file to a scratch folder.", ago: 290),
        entry("b3", .tool, "restic snapshots --latest 3", tool: "Bash", ago: 30),
      ],
      "mini-e2e": [
        entry("e1", .user, "Run the whole e2e suite against staging and tell me what fails.", ago: 7200),
        entry("e2", .tool, "212 passed (41m 12s)", tool: "Bash", ago: 1520),
        entry("e3", .assistant, "All 212 e2e tests pass against staging.", ago: 1500),
      ],
    ]
  }

  static func macMiniCatalog(at now: Date) -> RepoCatalog {
    RepoCatalog(repos: [
      RepoEntry(
        id: "/Users/demo/dev/webshop", name: "webshop", kind: .git,
        worktrees: [WorktreeEntry(path: "/Users/demo/dev/webshop", branch: "test/e2e-nightly", isMain: true)],
        lastSeenAt: now.addingTimeInterval(-1500)
      ),
      RepoEntry(
        id: "/Users/demo/dev/homelab", name: "homelab", kind: .git,
        worktrees: [WorktreeEntry(path: "/Users/demo/dev/homelab", branch: "main", isMain: true)],
        lastSeenAt: now.addingTimeInterval(-20)
      ),
    ], asOf: now)
  }

  /// Plugged in, so its pill shows no battery.
  static func hostStatus(_ profile: DemoProfile, at now: Date) -> HostStatus {
    guard profile == .macMini else {
      var status = hostStatus(at: now)
      status.localModelsVersion = 1
      status.hostName = profile.hostName
      return status
    }
    var status = HostStatus(
      hostName: profile.hostName,
      power: HostPower(onACPower: true, batteryPercent: nil, charging: nil),
      asOf: now
    )
    status.localModelsVersion = 1
    return status
  }
}

/// Main-actor like the laptop's figures they build on (TodayAndLimits.swift).
extension DemoScript {
  static func todayStats(_ profile: DemoProfile, at now: Date) -> TodayStats {
    guard profile == .macMini else { return todayStats(at: now) }
    var stats = TodayStats(
      dayStart: Calendar.current.startOfDay(for: now), agentSeconds: 2 * 3600 + 30 * 60,
      agentHoursSeconds: 10800, agentCount: 2, sessionsActive: 2,
      neededYou: 1, medianAnswerSeconds: 240, workingNow: 1, asOf: now
    )
    stats.answerCount = 1
    stats.topSessions = [.init(name: "Backups", seconds: 7200), .init(name: "End-to-end tests", seconds: 3600)]
    stats.repositories = [.init(name: "homelab", seconds: 7200), .init(name: "webshop", seconds: 3600)]
    stats.waits = [.init(name: "Backups", since: now.addingTimeInterval(-3600), answerSeconds: 240, pending: false)]
    return fitDemoWorkToDay(stats)
  }

  /// The same account as the laptop, read a few minutes earlier: the app shows each window once.
  static func usageLimits(_ profile: DemoProfile, at now: Date) -> UsageLimits {
    guard profile == .macMini else { return usageLimits(at: now) }
    var limits = usageLimits(at: now)
    limits.asOf = now.addingTimeInterval(-180)
    return limits
  }

  static func repoCatalog(_ profile: DemoProfile, at now: Date) -> RepoCatalog {
    profile == .macMini ? macMiniCatalog(at: now) : repoCatalog(at: now)
  }
}
