import Foundation
import TamokProtocol

/// The session event being evaluated against host notification rules (`TAM-255`).
public enum NotificationEvent: Equatable, Sendable {
  case needsYou
  case failed
  case done(workedFor: TimeInterval?)
  case ciFailed
  case ciRecovered
}

/// APNs delivery parameters selected by `NotificationPolicyEvaluator` when an alert is permitted.
public struct NotificationDeliveryDecision: Equatable, Sendable {
  /// APNs `aps.interruption-level` (`"time-sensitive"`, `"active"`, `"passive"`).
  public var interruptionLevel: String
  /// APNs `aps.sound` (`"default"` for time-sensitive/active, `nil` for passive).
  public var sound: String?
  /// APNs `apns-priority` header (`"10"` for time-sensitive/active, `"5"` for passive).
  public var apnsPriority: String

  public init(interruptionLevel: String, sound: String?, apnsPriority: String) {
    self.interruptionLevel = interruptionLevel
    self.sound = sound
    self.apnsPriority = apnsPriority
  }
}

/// Resolved policy for whether a `.working -> .idle`/`.done` transition produces a Done alert.
public struct DoneTransitionPolicy: Equatable, Sendable {
  public var enabled: Bool
  public var minimumWork: TimeInterval
  public var consumesOneShot: Bool

  public init(enabled: Bool, minimumWork: TimeInterval, consumesOneShot: Bool) {
    self.enabled = enabled
    self.minimumWork = minimumWork
    self.consumesOneShot = consumesOneShot
  }
}

/// Pure evaluator for granular notification tiers, per-event priorities, mute lists,
/// hierarchical scope overrides (`session -> worktree -> repo -> global`), one-shot Done alerts,
/// and minimum Done work duration (`TAM-255`).
public enum NotificationPolicyEvaluator {
  /// Returns whether a `.working -> .idle`/`.done` transition should produce a `.done` alert,
  /// the minimum work duration required, and whether an armed one-shot ping will be consumed.
  public static func doneTransitionPolicy(
    for session: SessionSummary,
    pushDone: Bool,
    preferences: NotificationPreferences,
    defaultMinimumDoneSeconds: TimeInterval = PushNotifier.minimumWorkForDone
  ) -> DoneTransitionPolicy {
    if isNotifyOnceDoneArmed(for: session, preferences: preferences) {
      return DoneTransitionPolicy(enabled: true, minimumWork: 0, consumesOneShot: true)
    }
    let minWork = preferences.minimumDoneSeconds.flatMap { $0 > 0 ? TimeInterval($0) : nil }
      ?? defaultMinimumDoneSeconds
    if let scopeMode = resolvedScope(for: session, preferences: preferences) {
      return DoneTransitionPolicy(enabled: scopeMode == .all, minimumWork: minWork, consumesOneShot: false)
    }
    return DoneTransitionPolicy(enabled: pushDone, minimumWork: minWork, consumesOneShot: false)
  }

  /// Returns APNs delivery parameters when `event` should notify, or `nil` when suppressed.
  public static func evaluate(
    event: NotificationEvent,
    session: SessionSummary,
    isPinned: Bool,
    preferences: NotificationPreferences,
    defaultMinimumDoneSeconds: TimeInterval = PushNotifier.minimumWorkForDone
  ) -> NotificationDeliveryDecision? {
    // One-shot "Ping once when done" bypasses mute, tier, silent Done priority, and minimum duration.
    if case .done = event, isNotifyOnceDoneArmed(for: session, preferences: preferences) {
      let effectivePriority = preferences.donePriority == .silent ? .active : preferences.donePriority
      return delivery(for: effectivePriority)
    }
    if let scopeMode = resolvedScope(for: session, preferences: preferences) {
      switch scopeMode {
      case .muted:
        return nil
      case .needsYouOnly:
        guard event == .needsYou || event == .failed || event == .ciFailed else { return nil }
        return delivery(for: priority(for: event, preferences: preferences))
      case .all:
        guard meetsDoneDuration(event: event, preferences: preferences, defaultMinimum: defaultMinimumDoneSeconds)
        else { return nil }
        let basePriority = priority(for: event, preferences: preferences)
        let effective = if case .done = event, basePriority == .silent {
          NotificationDeliveryPriority.active
        } else {
          basePriority
        }
        return delivery(for: effective)
      }
    }
    let effectivePinned = preferences.pinnedSessionIds.map { $0.contains(session.id) } ?? isPinned
    guard !isMuted(session: session, preferences: preferences),
          allowsTier(preferences.tier, event: event, isPinned: effectivePinned),
          meetsDoneDuration(event: event, preferences: preferences, defaultMinimum: defaultMinimumDoneSeconds)
    else { return nil }
    return delivery(for: priority(for: event, preferences: preferences))
  }

  /// Resolves the most specific explicit scope override (`session > worktree > repo`), or nil for global defaults.
  public static func resolvedScope(
    for session: SessionSummary,
    preferences: NotificationPreferences
  ) -> NotificationScopeMode? {
    // 1. Explicit session/tab rule (or legacy mutedSessionIds)
    if let exact = preferences.sessionRules[session.id] {
      return exact
    }
    if let matched = preferences.sessionRules.first(where: {
      NotificationPreferences.matchesSessionIdentifier($0.key, sessionId: session.id)
    })?.value {
      return matched
    }
    if preferences.mutedSessionIds.contains(where: {
      NotificationPreferences.matchesSessionIdentifier($0, sessionId: session.id)
    }) {
      return .muted
    }
    // 2. Explicit worktree rule (matched against session.cwd)
    if let cwd = session.cwd,
       let mode = NotificationPreferences.bestPathRule(for: cwd, in: preferences.worktreeRules)
    {
      return mode
    }
    // 3. Explicit repo rule (matched against repoRoot, falling back to cwd, plus legacy mutedRepoPaths)
    if let repo = session.repoRoot, let mode = NotificationPreferences.bestPathRule(
      for: repo,
      in: preferences.repoRules
    ) {
      return mode
    }
    if let cwd = session.cwd, let mode = NotificationPreferences.bestPathRule(for: cwd, in: preferences.repoRules) {
      return mode
    }
    if isRepoMutedLegacy(session: session, preferences: preferences) {
      return .muted
    }
    return nil
  }

  /// True when one-shot "Ping once when done" is armed for `session`.
  public static func isNotifyOnceDoneArmed(
    for session: SessionSummary,
    preferences: NotificationPreferences
  ) -> Bool {
    preferences.notifyOnceDoneSessionIds.contains {
      NotificationPreferences.matchesSessionIdentifier($0, sessionId: session.id)
    }
  }

  private static func allowsTier(_ tier: NotificationTier, event: NotificationEvent, isPinned: Bool) -> Bool {
    switch tier {
    case .all: true
    case .needsYouOnly: event == .needsYou || event == .failed
    case .pinnedOnly: isPinned
    }
  }

  private static func meetsDoneDuration(
    event: NotificationEvent,
    preferences: NotificationPreferences,
    defaultMinimum: TimeInterval
  ) -> Bool {
    guard case let .done(workedFor) = event else { return true }
    let threshold = preferences.minimumDoneSeconds.flatMap { $0 > 0 ? TimeInterval($0) : nil } ?? defaultMinimum
    guard let workedFor else { return false }
    return workedFor >= threshold
  }

  private static func priority(
    for event: NotificationEvent,
    preferences: NotificationPreferences
  ) -> NotificationDeliveryPriority {
    switch event {
    case .needsYou, .failed, .ciFailed: preferences.approvalPriority
    case .done, .ciRecovered: preferences.donePriority
    }
  }

  /// True when either `session.id` or `session`'s repository / working directory resolves to muted.
  public static func isMuted(session: SessionSummary, preferences: NotificationPreferences) -> Bool {
    resolvedScope(for: session, preferences: preferences) == .muted
  }

  private static func isRepoMutedLegacy(session: SessionSummary, preferences: NotificationPreferences) -> Bool {
    guard !preferences.mutedRepoPaths.isEmpty else { return false }
    let mutedRepos = Set(preferences.mutedRepoPaths.map(NotificationPreferences.normalizedRepoPath))
    if let repo = session.repoRoot.map(NotificationPreferences.normalizedRepoPath),
       matches(path: repo, in: mutedRepos)
    {
      return true
    }
    if let cwd = session.cwd.map(NotificationPreferences.normalizedRepoPath),
       matches(path: cwd, in: mutedRepos)
    {
      return true
    }
    return false
  }

  /// Maps a delivery priority onto APNs interruption level, sound, and `apns-priority` header.
  public static func delivery(for priority: NotificationDeliveryPriority) -> NotificationDeliveryDecision? {
    switch priority {
    case .timeSensitive:
      NotificationDeliveryDecision(interruptionLevel: "time-sensitive", sound: "default", apnsPriority: "10")
    case .active:
      NotificationDeliveryDecision(interruptionLevel: "active", sound: "default", apnsPriority: "10")
    case .passive:
      NotificationDeliveryDecision(interruptionLevel: "passive", sound: nil, apnsPriority: "5")
    case .silent:
      nil
    }
  }

  private static func matches(path: String, in mutedRepos: Set<String>) -> Bool {
    if mutedRepos.contains(path) {
      return true
    }
    for repo in mutedRepos where repo != "/" && path.hasPrefix(repo + "/") {
      return true
    }
    return false
  }
}
