import Foundation
import TamokProtocol

/// Local-first host scheduler managing automation ticks, quota guard pauses, optional `gh` watchers,
/// explicit `runNow` taps, completion notices, and clean shutdown (`TAM-249`).
public actor AutomationScheduler {
  public static let defaultTickInterval: Duration = .seconds(30)
  public static let quotaPauseLogCooldown: TimeInterval = 900

  struct DefaultEnvironment: Sendable {
    var fileURL: URL
    var starts: StartService
    var repos: RepoCatalogSource?
    var groups: InboxGroupStore
    var limits: UsageLimitsSource?
    var lookups: GitHubLookups
    var push: PushNotifier?
    var audit: AuditLog?
    var hostName: @Sendable () async -> String
    var pushPreview: @Sendable () async -> Bool
    var clock: any Clock<Duration>
  }

  private struct TrackedSession {
    var rule: AutomationRule
    var hasWorked = false
  }

  private let store: AutomationStore
  private let quotaGuard: AutomationQuotaGuard
  private let watcher: AutomationWatcher
  private let runner: AutomationRunner
  private let tickInterval: Duration
  private let clock: any Clock<Duration>
  private let now: @Sendable () -> Date
  private let calendar: Calendar
  private let notifyCompletion: AutomationRunner.NotifyHandler

  private var isShutDown = false
  private var baselineStartedAt: Date
  private var tickTask: Task<Void, Never>?
  private var completionTask: Task<Void, Never>?
  private var subscription: (registry: SessionRegistry, id: UUID)?
  private var activeSessions: [String: TrackedSession] = [:]
  private var lastQuotaPauseAtByRule: [String: Date] = [:]

  public init(
    store: AutomationStore,
    quotaGuard: AutomationQuotaGuard,
    watcher: AutomationWatcher,
    runner: AutomationRunner,
    tickInterval: Duration = AutomationScheduler.defaultTickInterval,
    clock: any Clock<Duration> = .continuous,
    now: @escaping @Sendable () -> Date = { Date() },
    calendar: Calendar = .current,
    notifyCompletion: @escaping AutomationRunner.NotifyHandler = { _, _, _, _ in }
  ) {
    self.store = store
    self.quotaGuard = quotaGuard
    self.watcher = watcher
    self.runner = runner
    self.tickInterval = tickInterval
    self.clock = clock
    self.now = now
    self.calendar = calendar
    self.notifyCompletion = notifyCompletion
    baselineStartedAt = now()
  }

  static func makeDefault(_ env: DefaultEnvironment) -> AutomationScheduler {
    let notify: AutomationRunner.NotifyHandler = { phase, rule, sessionId, summary in
      guard let push = env.push else { return }
      let notice = await AutomationPushNotice(
        phase: phase, rule: rule, hostName: env.hostName(), pushPreview: env.pushPreview(),
        sessionId: sessionId, summary: summary
      )
      _ = await push.sendAutomationNotice(notice)
    }
    let store = AutomationStore(fileURL: env.fileURL)
    let guardChecker = AutomationQuotaGuard(readLimits: { await env.limits?.latest })
    let watcher = AutomationWatcher(
      lookups: env.lookups,
      isCatalogRepo: { path in
        await env.repos?.latest?.catalog.repos.contains(where: { $0.kind == .git && $0.id == path }) == true
      }
    )
    let launcher = HostAutomationSessionLauncher(starts: env.starts, repos: env.repos)
    let runner = AutomationRunner(launcher: launcher, groups: env.groups, audit: env.audit, notify: notify)
    return AutomationScheduler(
      store: store, quotaGuard: guardChecker, watcher: watcher, runner: runner,
      clock: env.clock, notifyCompletion: notify
    )
  }

  public func start(registry: SessionRegistry? = nil) async {
    guard !isShutDown, tickTask == nil else { return }
    baselineStartedAt = now()
    let interval = tickInterval
    let activeClock = clock
    tickTask = Task { [weak self] in
      while !Task.isCancelled {
        do { try await activeClock.sleep(for: interval) } catch { return }
        await self?.tick()
      }
    }
    if let registry {
      let connection = await registry.connect(lastSeq: nil)
      guard !isShutDown else {
        await registry.disconnect(connection.id)
        return
      }
      subscription = (registry, connection.id)
      let stream = connection.stream
      completionTask = Task { [weak self] in
        for await frame in stream {
          await self?.handleFrame(frame)
        }
      }
    }
  }

  public func shutdown() async {
    isShutDown = true
    tickTask?.cancel()
    tickTask = nil
    completionTask?.cancel()
    completionTask = nil
    let activeSub = subscription
    subscription = nil
    if let activeSub {
      await activeSub.registry.disconnect(activeSub.id)
    }
  }

  public func snapshot() async throws -> AutomationsSnapshot {
    let state = try await store.load()
    let overview = await quotaGuard.overview(for: state.rules)
    return AutomationsSnapshot(
      rules: state.rules,
      recentRuns: state.recentRuns,
      quotaGuardPaused: overview.paused,
      weeklyPercentUsed: overview.weeklyPercentUsed
    )
  }

  public func upsertRule(_ rule: AutomationRule) async throws -> AutomationRuleUpsertResponse {
    let result = try await store.upsertRule(rule)
    return try await AutomationRuleUpsertResponse(rule: result.rule, snapshot: snapshot())
  }

  public func deleteRule(id: String) async throws -> AutomationDeleteResponse {
    _ = try await store.deleteRule(id: id)
    lastQuotaPauseAtByRule.removeValue(forKey: id)
    return try await AutomationDeleteResponse(deletedId: id, snapshot: snapshot())
  }

  public func toggleRule(id: String, enabled: Bool) async throws -> AutomationRuleUpsertResponse {
    let result = try await store.toggleRule(id: id, enabled: enabled)
    return try await AutomationRuleUpsertResponse(rule: result.rule, snapshot: snapshot())
  }

  /// Explicit user tap: runs one rule now while still enforcing isolated worktrees and the weekly quota guard.
  public func runNow(ruleId: String, requestedBy: String = "automation:manual") async throws -> AutomationRunResponse {
    guard !isShutDown else {
      throw AutomationStoreError.storage("Automation scheduler is shutting down.")
    }
    let state = try await store.load()
    guard let rule = state.rules.first(where: { $0.id == ruleId }) else {
      throw AutomationStoreError.notFound(ruleId)
    }
    let record = await evaluateAndRun(rule, isManual: true, actorId: requestedBy)
    return try await AutomationRunResponse(record: record, snapshot: snapshot())
  }

  /// True when at least one enabled automation rule relies on the weekly quota guard (`UsageLimitsSource` hint).
  public func hasEnabledRulesWithQuotaGuard() async -> Bool {
    guard !isShutDown, let state = try? await store.load() else { return false }
    return state.rules.contains { $0.enabled && $0.weeklyQuotaPausePercent > 0 }
  }

  /// Evaluates all enabled rules once. Public for deterministic unit tests.
  @discardableResult
  public func tick() async -> [AutomationRunRecord] {
    guard !isShutDown, let state = try? await store.load() else { return [] }
    let time = now()
    var records: [AutomationRunRecord] = []
    for rule in state.rules where rule.enabled {
      guard !isShutDown else { break }
      switch rule.trigger {
      case .intervalMinutes, .dailyAt:
        let last = state.lastFiredAtByRule[rule.id]
        guard isScheduledRuleDue(rule.trigger, lastFiredAt: last, at: time) else { continue }
        if let record = await evaluateScheduled(rule, actorId: "automation:schedule", at: time) {
          records.append(record)
        }
      case .prReviewComments, .ciFailure:
        if let record = await evaluateWatcher(rule, isManual: false, actorId: "automation:watcher", at: time) {
          records.append(record)
        }
      }
    }
    return records
  }

  var trackedSessionCount: Int {
    activeSessions.count
  }

  func handleFrame(_ frame: ServerFrame) async {
    guard !isShutDown else { return }
    switch frame {
    case let .sessionRemoved(_, id):
      activeSessions.removeValue(forKey: id)
    case let .sessionUpdated(_, session):
      guard var tracked = activeSessions[session.id] else { return }
      switch session.state {
      case .working:
        tracked.hasWorked = true
        activeSessions[session.id] = tracked
      case .done:
        activeSessions.removeValue(forKey: session.id)
        await notifyCompletion(.completed, tracked.rule, session.id, "Automation session finished (\(session.title)).")
      case .idle where tracked.hasWorked:
        activeSessions.removeValue(forKey: session.id)
        await notifyCompletion(.completed, tracked.rule, session.id, "Automation session finished (\(session.title)).")
      case .failed:
        activeSessions.removeValue(forKey: session.id)
        await notifyCompletion(.failed, tracked.rule, session.id, "Automation session failed (\(session.title)).")
      case .idle, .needsYou, .unknown:
        break
      }
    default:
      break
    }
  }
}

private extension AutomationScheduler {
  func evaluateAndRun(_ rule: AutomationRule, isManual: Bool, actorId: String) async -> AutomationRunRecord {
    let time = now()
    if rule.trigger.requiresGitHubLookups {
      if let record = await evaluateWatcher(rule, isManual: isManual, actorId: actorId, at: time) {
        return record
      }
      return await recordSkipped(ruleId: rule.id, at: time, summary: "No new external events found.")
    }
    if let record = await evaluateScheduled(rule, actorId: actorId, at: time, forceLogQuotaPause: isManual) {
      return record
    }
    return await recordSkipped(ruleId: rule.id, at: time, summary: "Rule skipped.")
  }

  func evaluateScheduled(
    _ rule: AutomationRule, actorId: String, at time: Date, forceLogQuotaPause: Bool = false
  ) async -> AutomationRunRecord? {
    if case let .paused(_, _, reason) = await quotaGuard.evaluate(for: rule) {
      return await recordQuotaPause(for: rule, reason: reason, at: time, force: forceLogQuotaPause)
    }
    let record = await runner.execute(rule: rule, event: nil, actorId: actorId)
    _ = try? await store.recordRun(record)
    try? await store.setLastFiredAt(time, for: rule.id)
    if record.outcome == .started, let sessionId = record.sessionId {
      activeSessions[sessionId] = TrackedSession(rule: rule)
    }
    return record
  }

  func evaluateWatcher(
    _ rule: AutomationRule, isManual: Bool, actorId: String, at time: Date
  ) async -> AutomationRunRecord? {
    guard watcher.isGitHubOptInEnabled else {
      guard isManual else { return nil }
      return await recordSkipped(ruleId: rule.id, at: time, summary: "GitHub lookups are disabled in host settings.")
    }
    // Check weekly quota guard BEFORE calling `gh` so paused rules never consume GitHub API quota or event IDs.
    if case let .paused(_, _, reason) = await quotaGuard.evaluate(for: rule) {
      return await recordQuotaPause(for: rule, reason: reason, at: time, force: isManual)
    }
    let seen = await (try? store.seenEventIDs(for: rule.id)) ?? []
    switch await watcher.poll(rule: rule, seenIDs: seen) {
    case .notApplicable, .noNewEvents:
      return isManual ? await recordSkipped(ruleId: rule.id, at: time, summary: "No new matching GitHub events.") : nil
    case .disabledByOptIn:
      let msg = "GitHub lookups are disabled in host settings."
      return isManual ? await recordSkipped(ruleId: rule.id, at: time, summary: msg) : nil
    case let .unavailable(reason):
      guard isManual else { return nil }
      let record = AutomationRunRecord(
        id: UUID().uuidString.lowercased(), ruleId: rule.id, startedAt: time, outcome: .failed, summary: reason
      )
      _ = try? await store.recordRun(record)
      return record
    case let .event(event):
      return await launchWatchedEvent(event, for: rule, actorId: actorId, at: time)
    }
  }

  func launchWatchedEvent(
    _ event: AutomationWatchEvent, for rule: AutomationRule, actorId: String, at time: Date
  ) async -> AutomationRunRecord {
    let record = await runner.execute(rule: rule, event: event, actorId: actorId)
    _ = try? await store.recordRun(record)
    if record.outcome == .started {
      try? await store.markSeenEventIDs(event.eventIDs, for: rule.id)
      try? await store.setLastFiredAt(time, for: rule.id)
      if let sessionId = record.sessionId {
        activeSessions[sessionId] = TrackedSession(rule: rule)
      }
    }
    return record
  }

  func recordSkipped(ruleId: String, at time: Date, summary: String) async -> AutomationRunRecord {
    let record = AutomationRunRecord(
      id: UUID().uuidString.lowercased(), ruleId: ruleId, startedAt: time,
      outcome: .skippedNoEvent, summary: summary
    )
    _ = try? await store.recordRun(record)
    return record
  }

  func recordQuotaPause(
    for rule: AutomationRule, reason: String, at time: Date, force: Bool
  ) async -> AutomationRunRecord? {
    if !force, let previous = lastQuotaPauseAtByRule[rule.id],
       time.timeIntervalSince(previous) < Self.quotaPauseLogCooldown
    {
      return nil
    }
    lastQuotaPauseAtByRule[rule.id] = time
    let record = AutomationRunRecord(
      id: UUID().uuidString.lowercased(), ruleId: rule.id, startedAt: time,
      outcome: .pausedQuotaGuard, summary: reason
    )
    _ = try? await store.recordRun(record)
    await notifyCompletion(.pausedQuotaGuard, rule, nil, reason)
    return record
  }

  func isScheduledRuleDue(_ trigger: AutomationTrigger, lastFiredAt: Date?, at time: Date) -> Bool {
    switch trigger {
    case let .intervalMinutes(minutes):
      let reference = lastFiredAt ?? baselineStartedAt
      return time.timeIntervalSince(reference) >= Double(minutes * 60)
    case let .dailyAt(hour, minute):
      if let lastFiredAt, calendar.isDate(lastFiredAt, inSameDayAs: time) {
        return false
      }
      let components = calendar.dateComponents([.hour, .minute], from: time)
      return (components.hour ?? 0) * 60 + (components.minute ?? 0) >= hour * 60 + minute
    case .prReviewComments, .ciFailure:
      return false
    }
  }
}
