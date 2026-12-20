import Foundation

// MARK: - Local-First Automations (TAM-249)

/// Bounds and defaults for host-local automations (docs/CLAUDE.md 2026-11-28 automations rules).
public enum AutomationLimits {
  public static let maxRules = 50
  public static let maxRecentRuns = 200
  public static let maxPromptCharacters = 4000
  public static let maxUntrustedContextCharacters = 2000
  public static let minIntervalMinutes = 15
  public static let maxIntervalMinutes = 7 * 24 * 60
  public static let defaultWeeklyQuotaPausePercent = 80
  public static let minWeeklyQuotaPausePercent = 1
  public static let maxWeeklyQuotaPausePercent = 95
  public static let defaultInboxGroup = "Automatic"
  public static let maxRuleIDCharacters = 128
  public static let maxNameCharacters = 120
  public static let maxSummaryCharacters = 500
  public static let maxBranchBytes = 120
}

/// Built-in automation templates that start fresh sessions in isolated worktrees.
public enum AutomationTemplate: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
  case prReview
  case bugReproduction
  case dailyDigest
  case custom

  public var title: String {
    switch self {
    case .prReview: "PR Review"
    case .bugReproduction: "Bug Reproduction"
    case .dailyDigest: "Daily Digest"
    case .custom: "Custom"
    }
  }

  public var summary: String {
    switch self {
    case .prReview: "Inspect recent pull request feedback and draft focused follow-up fixes."
    case .bugReproduction: "Reproduce a failing test or issue in isolation and propose a minimal fix."
    case .dailyDigest: "Summarize recent repository activity and test health without altering main."
    case .custom: "Run your own prompt inside a fresh isolated worktree and branch."
    }
  }

  public var defaultPrompt: String {
    switch self {
    case .prReview:
      "Review the latest pull request feedback and diff. Summarize findings, run focused tests, and "
        + "prepare a minimal fix on this isolated branch if appropriate."
    case .bugReproduction:
      "Investigate the failure or bug context below, write a minimal failing reproduction test first, "
        + "and implement a focused fix on this isolated branch."
    case .dailyDigest:
      "Produce a concise daily repository digest covering recent commits, failing checks, and "
        + "actionable next steps. Leave the working tree clean unless a draft PR is explicitly requested."
    case .custom:
      ""
    }
  }
}

/// When a local automation rule is eligible to start a new isolated session.
public enum AutomationTrigger: Codable, Equatable, Hashable, Sendable {
  case intervalMinutes(Int)
  case dailyAt(hour: Int, minute: Int)
  case prReviewComments(repoPath: String)
  case ciFailure(repoPath: String)

  public var requiresGitHubLookups: Bool {
    switch self {
    case .prReviewComments, .ciFailure: true
    case .intervalMinutes, .dailyAt: false
    }
  }

  public var displayLabel: String {
    switch self {
    case let .intervalMinutes(minutes):
      minutes % 60 == 0 && minutes >= 60
        ? (minutes == 60 ? "Every hour" : "Every \(minutes / 60) hours")
        : "Every \(minutes) min"
    case let .dailyAt(hour, minute):
      "Daily at \(hour < 10 ? "0\(hour)" : "\(hour)"):\(minute < 10 ? "0\(minute)" : "\(minute)")"
    case .prReviewComments: "On PR review comments"
    case .ciFailure: "On CI failure"
    }
  }
}

/// One user-configured local automation rule. Never targets an existing session.
public struct AutomationRule: Codable, Equatable, Hashable, Identifiable, Sendable {
  public var id: String
  public var name: String
  public var enabled: Bool
  public var repoPath: String
  public var agentKind: StartAgent
  public var template: AutomationTemplate
  public var trigger: AutomationTrigger
  public var customPrompt: String?
  /// Pause automatically whenever weekly quota used is at or above this percentage (default 80, capped at 95).
  public var weeklyQuotaPausePercent: Int
  /// Inbox group assigned to sessions started by this rule (default "Automatic").
  public var inboxGroup: String

  public init(
    id: String,
    name: String,
    enabled: Bool = true,
    repoPath: String,
    agentKind: StartAgent = .claude,
    template: AutomationTemplate,
    trigger: AutomationTrigger,
    customPrompt: String? = nil,
    weeklyQuotaPausePercent: Int = AutomationLimits.defaultWeeklyQuotaPausePercent,
    inboxGroup: String = AutomationLimits.defaultInboxGroup
  ) {
    self.id = id
    self.name = name
    self.enabled = enabled
    self.repoPath = repoPath
    self.agentKind = agentKind
    self.template = template
    self.trigger = trigger
    self.customPrompt = customPrompt
    self.weeklyQuotaPausePercent = weeklyQuotaPausePercent
    self.inboxGroup = inboxGroup
  }
}

/// Outcome of one scheduled, watcher-triggered, or user-triggered automation attempt.
public enum AutomationRunOutcome: String, Codable, Equatable, Hashable, Sendable {
  case started
  case pausedQuotaGuard = "paused_quota_guard"
  case skippedNoEvent = "skipped_no_event"
  case failed

  public var title: String {
    switch self {
    case .started: "Started"
    case .pausedQuotaGuard: "Paused (Quota Guard)"
    case .skippedNoEvent: "Skipped"
    case .failed: "Failed"
    }
  }
}

/// Bounded log entry for one automation evaluation or launch.
public struct AutomationRunRecord: Codable, Equatable, Hashable, Identifiable, Sendable {
  public var id: String
  public var ruleId: String
  public var startedAt: Date
  public var outcome: AutomationRunOutcome
  public var sessionId: String?
  public var worktreeBranch: String?
  public var summary: String

  public init(
    id: String,
    ruleId: String,
    startedAt: Date,
    outcome: AutomationRunOutcome,
    sessionId: String? = nil,
    worktreeBranch: String? = nil,
    summary: String
  ) {
    self.id = id
    self.ruleId = ruleId
    self.startedAt = startedAt
    self.outcome = outcome
    self.sessionId = sessionId
    self.worktreeBranch = worktreeBranch
    self.summary = summary
  }
}

/// Host snapshot of configured automations, recent run history, and live weekly quota guard state.
public struct AutomationsSnapshot: Codable, Equatable, Hashable, Sendable {
  public var rules: [AutomationRule]
  public var recentRuns: [AutomationRunRecord]
  public var quotaGuardPaused: Bool
  public var weeklyPercentUsed: Double?

  public init(
    rules: [AutomationRule] = [],
    recentRuns: [AutomationRunRecord] = [],
    quotaGuardPaused: Bool = false,
    weeklyPercentUsed: Double? = nil
  ) {
    self.rules = rules
    self.recentRuns = recentRuns
    self.quotaGuardPaused = quotaGuardPaused
    self.weeklyPercentUsed = weeklyPercentUsed
  }
}

public struct AutomationToggleRequest: Codable, Equatable, Sendable {
  public var enabled: Bool

  public init(enabled: Bool) {
    self.enabled = enabled
  }
}

public struct AutomationRuleUpsertResponse: Codable, Equatable, Sendable {
  public var rule: AutomationRule
  public var snapshot: AutomationsSnapshot

  public init(rule: AutomationRule, snapshot: AutomationsSnapshot) {
    self.rule = rule
    self.snapshot = snapshot
  }
}

public struct AutomationDeleteResponse: Codable, Equatable, Sendable {
  public var deletedId: String
  public var snapshot: AutomationsSnapshot

  public init(deletedId: String, snapshot: AutomationsSnapshot) {
    self.deletedId = deletedId
    self.snapshot = snapshot
  }
}

public struct AutomationRunResponse: Codable, Equatable, Sendable {
  public var record: AutomationRunRecord
  public var snapshot: AutomationsSnapshot

  public init(record: AutomationRunRecord, snapshot: AutomationsSnapshot) {
    self.record = record
    self.snapshot = snapshot
  }
}
