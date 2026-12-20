#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import Synchronization
import TamokProtocol

/// Close-on-exec pipe creation for host automation subprocesses so spawned children never leak open pipe FDs.
enum AutomationProcessLaunch {
  private static let lock = Mutex(())

  static func pipe() -> Pipe {
    lock.withLock { _ in
      let pipe = Pipe()
      for fd in [pipe.fileHandleForReading.fileDescriptor, pipe.fileHandleForWriting.fileDescriptor] {
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
      }
      return pipe
    }
  }
}

/// Fully validated request to launch one brand-new isolated automation session (`TAM-249`).
/// Never targets an existing session; `branch` is always a fresh `auto/...` branch.
public struct AutomationLaunchRequest: Equatable, Sendable {
  public var runId: String
  public var rule: AutomationRule
  public var repoPath: String
  public var branch: String
  public var agent: StartAgent
  public var brief: String
  public var inboxGroup: String

  public init(
    runId: String,
    rule: AutomationRule,
    repoPath: String,
    branch: String,
    agent: StartAgent,
    brief: String,
    inboxGroup: String
  ) {
    self.runId = runId
    self.rule = rule
    self.repoPath = repoPath
    self.branch = branch
    self.agent = agent
    self.brief = brief
    self.inboxGroup = inboxGroup
  }
}

/// Result of creating an isolated worktree and launching a fresh automation session.
public struct AutomationLaunchOutcome: Equatable, Sendable {
  public var sessionId: String
  public var cwd: String
  public var branch: String

  public init(sessionId: String, cwd: String, branch: String) {
    self.sessionId = sessionId
    self.cwd = cwd
    self.branch = branch
  }
}

public enum AutomationLaunchError: Error, Equatable, Sendable {
  case unsafeBranch(String)
  case repoUnavailable(String)
  case targetUnavailable(String)
  case launchFailed(String)

  public var message: String {
    switch self {
    case let .unsafeBranch(branch):
      "Refused unsafe automation branch '\(branch)'. Only isolated auto/... branches are allowed."
    case let .repoUnavailable(path):
      "Git repository '\(path)' is not in this host's catalog."
    case let .targetUnavailable(path):
      "No terminal target is available to launch a session in '\(path)'."
    case let .launchFailed(reason):
      reason
    }
  }

  public var auditReason: String {
    switch self {
    case .unsafeBranch: "unsafeBranch"
    case .repoUnavailable: "repoUnavailable"
    case .targetUnavailable: "targetUnavailable"
    case .launchFailed: "launchFailed"
    }
  }

  public var auditResultCode: WireErrorCode {
    switch self {
    case .unsafeBranch, .repoUnavailable, .targetUnavailable: .refused
    case .launchFailed: .adapterFailed
    }
  }
}

/// Abstracts isolated session creation so tests never spawn real git worktrees or agent processes.
public protocol AutomationSessionLauncher: Sendable {
  func launchIsolated(_ request: AutomationLaunchRequest) async throws -> AutomationLaunchOutcome
}

/// Production launcher: starts a brand-new session through `StartService` with a mandatory `auto/...` worktree branch.
/// Never writes to an existing session and never passes a `conversationId`.
public struct HostAutomationSessionLauncher: AutomationSessionLauncher {
  private let starts: StartService
  private let repos: RepoCatalogSource?

  public init(starts: StartService, repos: RepoCatalogSource?) {
    self.starts = starts
    self.repos = repos
  }

  public func launchIsolated(_ request: AutomationLaunchRequest) async throws -> AutomationLaunchOutcome {
    guard AutomationSafety.isSafeAutomationBranch(request.branch) else {
      throw AutomationLaunchError.unsafeBranch(request.branch)
    }
    guard let repo = await repos?.latest?.catalog.repos.first(where: {
      $0.kind == .git && $0.id == request.repoPath
    }) else {
      throw AutomationLaunchError.repoUnavailable(request.repoPath)
    }
    let options = try await starts.options(
      requestId: "auto-options-\(request.runId)",
      repoId: repo.id,
      path: repo.id
    )
    guard let target = options.targets.first else {
      throw AutomationLaunchError.targetUnavailable(repo.id)
    }
    let startRequest = StartSessionRequest(
      sourceId: target.sourceId,
      targetId: target.id,
      place: StartPlace(repoId: repo.id, path: repo.id, newBranch: request.branch),
      agent: request.agent,
      brief: request.brief
    )
    let result = await starts.startLocally(startRequest, requestId: "auto-\(request.runId)")
    if let error = result.error {
      throw AutomationLaunchError.launchFailed(error.message)
    }
    guard let sessionId = result.sessionId, !sessionId.isEmpty else {
      throw AutomationLaunchError.launchFailed("The host did not report a new session ID.")
    }
    return AutomationLaunchOutcome(sessionId: sessionId, cwd: result.cwd ?? repo.id, branch: request.branch)
  }
}

/// Executes one admitted automation rule inside a fresh isolated worktree, tags its inbox group, and emits
/// an E2E-encrypted push notice.
public struct AutomationRunner: Sendable {
  public typealias NotifyHandler = @Sendable (
    AutomationPushPhase, AutomationRule, String?, String
  ) async -> Void

  private let launcher: any AutomationSessionLauncher
  private let groups: InboxGroupStore?
  private let audit: AuditLog?
  private let notify: NotifyHandler
  private let now: @Sendable () -> Date
  private let makeRunID: @Sendable () -> String

  public init(
    launcher: any AutomationSessionLauncher,
    groups: InboxGroupStore? = nil,
    audit: AuditLog? = nil,
    notify: @escaping NotifyHandler = { _, _, _, _ in },
    now: @escaping @Sendable () -> Date = { Date() },
    makeRunID: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }
  ) {
    self.launcher = launcher
    self.groups = groups
    self.audit = audit
    self.notify = notify
    self.now = now
    self.makeRunID = makeRunID
  }

  public static func triggerKind(_ trigger: AutomationTrigger) -> String {
    switch trigger {
    case .intervalMinutes: "intervalMinutes"
    case .dailyAt: "dailyAt"
    case .prReviewComments: "prReviewComments"
    case .ciFailure: "ciFailure"
    }
  }

  public func execute(
    rule: AutomationRule,
    event: AutomationWatchEvent? = nil,
    actorId: String = "automation:schedule"
  ) async -> AutomationRunRecord {
    let timestamp = now()
    let runId = makeRunID()
    let branch = AutomationSafety.worktreeBranchName(for: rule, at: timestamp, suffix: String(runId.prefix(6)))
    guard AutomationSafety.isSafeAutomationBranch(branch) else {
      let message = AutomationLaunchError.unsafeBranch(branch).message
      await recordLaunchOutcome(LaunchAuditRecord(
        actorId: actorId, rule: rule, branch: branch, sessionId: "",
        result: WireErrorCode.refused.rawValue, reason: "unsafeBranch", time: timestamp
      ))
      await notify(.failed, rule, nil, message)
      return AutomationRunRecord(id: runId, ruleId: rule.id, startedAt: timestamp, outcome: .failed, summary: message)
    }
    let request = AutomationLaunchRequest(
      runId: runId,
      rule: rule,
      repoPath: rule.repoPath,
      branch: branch,
      agent: rule.agentKind,
      brief: AutomationSafety.buildPrompt(for: rule, untrustedEventContext: event?.untrustedContext),
      inboxGroup: rule.inboxGroup
    )
    return await performLaunch(request, event: event, actorId: actorId, timestamp: timestamp)
  }

  private struct LaunchAuditRecord {
    var actorId: String
    var rule: AutomationRule
    var branch: String
    var sessionId: String
    var result: String
    var reason: String?
    var time: Date
  }

  private func recordLaunchIntent(
    _ request: AutomationLaunchRequest,
    actorId: String,
    at timestamp: Date
  ) async -> Bool {
    guard let audit else { return true }
    let detail = Self.launchDetail(rule: request.rule, branch: request.branch, sessionId: nil, reason: nil)
    let intent = AuditEntry(
      time: timestamp, deviceId: actorId, sessionId: "", kind: .automationLaunch,
      byteCount: 0, result: AuditEntry.requested, detail: detail
    )
    do {
      try await audit.recordIntent(intent)
      return true
    } catch {
      return false
    }
  }

  private func performLaunch(
    _ request: AutomationLaunchRequest, event: AutomationWatchEvent?, actorId: String, timestamp: Date
  ) async -> AutomationRunRecord {
    guard await recordLaunchIntent(request, actorId: actorId, at: timestamp) else {
      let message = AuditLog.unavailable.message
      await notify(.failed, request.rule, nil, message)
      return AutomationRunRecord(
        id: request.runId, ruleId: request.rule.id, startedAt: timestamp, outcome: .failed,
        worktreeBranch: request.branch, summary: message
      )
    }
    do {
      let outcome = try await launcher.launchIsolated(request)
      if let groups {
        try? await groups.tagAutomationSession(outcome.sessionId, groupName: request.rule.inboxGroup)
      }
      await recordLaunchOutcome(LaunchAuditRecord(
        actorId: actorId, rule: request.rule, branch: outcome.branch, sessionId: outcome.sessionId,
        result: "ok", reason: nil, time: now()
      ))
      let detail = event.map { "\($0.summary) · branch \(outcome.branch)" }
        ?? "Started isolated session on \(outcome.branch)"
      await notify(.started, request.rule, outcome.sessionId, detail)
      return AutomationRunRecord(
        id: request.runId, ruleId: request.rule.id, startedAt: timestamp, outcome: .started,
        sessionId: outcome.sessionId, worktreeBranch: outcome.branch, summary: detail
      )
    } catch let error as AutomationLaunchError {
      return await recordFailure(
        request, actorId: actorId, timestamp: timestamp,
        failure: LaunchFailure(
          result: error.auditResultCode.rawValue,
          reason: error.auditReason,
          message: error.message
        )
      )
    } catch {
      return await recordFailure(
        request, actorId: actorId, timestamp: timestamp,
        failure: LaunchFailure(
          result: WireErrorCode.adapterFailed.rawValue,
          reason: "launchFailed",
          message: "Failed to launch automation: \(error.localizedDescription)"
        )
      )
    }
  }

  private struct LaunchFailure {
    var result: String
    var reason: String
    var message: String
  }

  private func recordFailure(
    _ request: AutomationLaunchRequest,
    actorId: String,
    timestamp: Date,
    failure: LaunchFailure
  ) async -> AutomationRunRecord {
    await recordLaunchOutcome(LaunchAuditRecord(
      actorId: actorId, rule: request.rule, branch: request.branch, sessionId: "",
      result: failure.result, reason: failure.reason, time: now()
    ))
    await notify(.failed, request.rule, nil, failure.message)
    return AutomationRunRecord(
      id: request.runId, ruleId: request.rule.id, startedAt: timestamp, outcome: .failed,
      worktreeBranch: request.branch, summary: failure.message
    )
  }

  private func recordLaunchOutcome(_ record: LaunchAuditRecord) async {
    guard let audit else { return }
    let detail = Self.launchDetail(
      rule: record.rule, branch: record.branch,
      sessionId: record.sessionId.isEmpty ? nil : record.sessionId, reason: record.reason
    )
    await audit.recordOutcome(AuditEntry(
      time: record.time, deviceId: record.actorId, sessionId: record.sessionId, kind: .automationLaunch,
      byteCount: 0, result: record.result, detail: detail
    ))
  }

  private static func launchDetail(
    rule: AutomationRule, branch: String, sessionId: String?, reason: String?
  ) -> String {
    var parts = [
      "rule=\(rule.id)",
      "trigger=\(triggerKind(rule.trigger))",
      "repo=\(rule.repoPath)",
      "branch=\(branch)",
    ]
    if let sessionId {
      parts.append("session=\(sessionId)")
    }
    if let reason {
      parts.append("reason=\(reason)")
    }
    return parts.joined(separator: " ")
  }
}

extension InboxGroupStore {
  /// Ensures `groupName` (default `"Automatic"`) exists and assigns ONLY `sessionId` to it without altering
  /// manual folder groupings.
  func tagAutomationSession(_ sessionId: String, groupName: String) throws {
    let trimmed = groupName.trimmingCharacters(in: .whitespacesAndNewlines)
    let targetName = trimmed.isEmpty ? AutomationLimits.defaultInboxGroup : trimmed
    try update { layout in
      let groupID: UUID
      if let existing = layout.groups.first(where: { $0.name.caseInsensitiveCompare(targetName) == .orderedSame }) {
        groupID = existing.id
      } else {
        guard layout.groups.count < InboxGroups.maxGroups else { return }
        let created = InboxGroupDefinition(id: UUID(), name: targetName, tint: .slate)
        layout.groups.append(created)
        groupID = created.id
      }
      layout.pinnedSessions[sessionId] = groupID
    }
  }
}
