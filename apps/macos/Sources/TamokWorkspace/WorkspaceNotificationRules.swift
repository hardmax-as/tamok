import Foundation
import TamokClient
import TamokProtocol

/// Scoped repo/worktree/tab overrides, one-shot "Ping once when done", and host push sync.
extension WorkspaceNotificationSettings {
  func explicitRepoRule(for repoPath: String) -> NotificationScopeMode? {
    repoRules[NotificationPreferences.normalizedRepoPath(repoPath)]
  }

  func setRepoRule(_ mode: NotificationScopeMode?, for repoPath: String) {
    let normalized = NotificationPreferences.normalizedRepoPath(repoPath)
    guard !normalized.isEmpty else { return }
    if let mode {
      repoRules[normalized] = mode
    } else {
      repoRules.removeValue(forKey: normalized)
    }
    saveRules(repoRules, key: "repoRules")
  }

  func explicitWorktreeRule(for worktreePath: String) -> NotificationScopeMode? {
    worktreeRules[NotificationPreferences.normalizedRepoPath(worktreePath)]
  }

  func setWorktreeRule(_ mode: NotificationScopeMode?, for worktreePath: String) {
    let normalized = NotificationPreferences.normalizedRepoPath(worktreePath)
    guard !normalized.isEmpty else { return }
    if let mode {
      worktreeRules[normalized] = mode
    } else {
      worktreeRules.removeValue(forKey: normalized)
    }
    saveRules(worktreeRules, key: "worktreeRules")
  }

  func explicitSessionRule(for key: HostSessionKey?) -> NotificationScopeMode? {
    guard let key else { return nil }
    if let explicit = sessionRules[key.text] {
      return explicit
    }
    return muted.contains(key.text) ? .muted : nil
  }

  func setSessionRule(_ mode: NotificationScopeMode?, for key: HostSessionKey) {
    if let mode {
      sessionRules[key.text] = mode
    } else {
      sessionRules.removeValue(forKey: key.text)
    }
    setMutedList(Self.updating(muted, key.text, present: mode == .muted))
    saveRules(sessionRules, key: "sessionRules")
  }

  func isNotifyOnceDone(_ key: HostSessionKey?) -> Bool {
    key.map { notifyOnceDone.contains($0.text) } ?? false
  }

  func setNotifyOnceDone(_ armed: Bool, for key: HostSessionKey) {
    guard notifyOnceDone.contains(key.text) != armed else { return }
    setNotifyOnceDoneList(Self.updating(notifyOnceDone, key.text, present: armed))
  }

  /// Resolves the winning explicit rule across `session -> worktree -> repo`, or nil when inheriting global defaults.
  func effectiveMode(
    for key: HostSessionKey?,
    worktreePath: String?,
    repoPath: String?
  ) -> NotificationScopeMode? {
    if let explicit = explicitSessionRule(for: key) {
      return explicit
    }
    if let worktreePath, let mode = NotificationPreferences.bestPathRule(for: worktreePath, in: worktreeRules) {
      return mode
    }
    if let repoPath, let mode = NotificationPreferences.bestPathRule(for: repoPath, in: repoRules) {
      return mode
    }
    if let worktreePath, let mode = NotificationPreferences.bestPathRule(for: worktreePath, in: repoRules) {
      return mode
    }
    return nil
  }

  var hasScopedRules: Bool {
    !repoRules.isEmpty || !worktreeRules.isEmpty || !sessionRules.isEmpty || !notifyOnceDone.isEmpty
  }

  func clearScopedRules() {
    repoRules = [:]
    worktreeRules = [:]
    sessionRules = [:]
    setMutedList([])
    setNotifyOnceDoneList([])
    saveRules(repoRules, key: "repoRules")
    saveRules(worktreeRules, key: "worktreeRules")
    saveRules(sessionRules, key: "sessionRules")
  }

  /// Projects Workspace's scoped rules onto `base` so `tamok-host` applies the same repo/worktree/tab
  /// rules and one-shot Done alerts to iPhone push notifications.
  func mergingIntoHostPreferences(
    _ base: NotificationPreferences,
    hostSessionID: (HostSessionKey) -> String?
  ) -> NotificationPreferences {
    var updated = base.sanitized()
    updated.repoRules = repoRules
    updated.worktreeRules = worktreeRules
    updated.mutedRepoPaths.removeAll { path in
      repoRules[NotificationPreferences.normalizedRepoPath(path)] != nil
    }
    var mappedSessionRules: [String: NotificationScopeMode] = [:]
    for (rawKey, mode) in sessionRules {
      guard let key = HostSessionKey(rawKey), let sid = hostSessionID(key) else { continue }
      mappedSessionRules[sid] = mode
    }
    for rawKey in muted {
      guard let key = HostSessionKey(rawKey), let sid = hostSessionID(key), mappedSessionRules[sid] == nil
      else { continue }
      mappedSessionRules[sid] = .muted
    }
    updated.sessionRules = mappedSessionRules
    updated.mutedSessionIds.removeAll { sid in
      mappedSessionRules.keys.contains { NotificationPreferences.matchesSessionIdentifier($0, sessionId: sid) }
    }
    updated.notifyOnceDoneSessionIds = notifyOnceDone.compactMap { rawKey in
      guard let key = HostSessionKey(rawKey) else { return nil }
      return hostSessionID(key)
    }
    return updated.sanitized()
  }

  /// Applies scoped rules coming from `tamok-host` (e.g. changed on iPhone or auto-disarmed one-shot ping).
  func applyingHostPreferences(
    _ preferences: NotificationPreferences,
    workspaceKey: (String) -> HostSessionKey?
  ) {
    let clean = preferences.sanitized()
    var nextRepoRules = clean.repoRules
    for mutedRepo in clean.mutedRepoPaths where nextRepoRules[mutedRepo] == nil {
      nextRepoRules[mutedRepo] = .muted
    }
    if nextRepoRules != repoRules {
      repoRules = nextRepoRules
      saveRules(repoRules, key: "repoRules")
    }
    if clean.worktreeRules != worktreeRules {
      worktreeRules = clean.worktreeRules
      saveRules(worktreeRules, key: "worktreeRules")
    }
    var nextSessionRules: [String: NotificationScopeMode] = [:]
    for (sid, mode) in clean.sessionRules {
      if let key = workspaceKey(sid) {
        nextSessionRules[key.text] = mode
      }
    }
    for sid in clean.mutedSessionIds {
      if let key = workspaceKey(sid), nextSessionRules[key.text] == nil {
        nextSessionRules[key.text] = .muted
      }
    }
    if nextSessionRules != sessionRules {
      sessionRules = nextSessionRules
      saveRules(sessionRules, key: "sessionRules")
      setMutedList(nextSessionRules.filter { $0.value == .muted }.map(\.key).sorted())
    }
    let nextOneShot = clean.notifyOnceDoneSessionIds.compactMap { workspaceKey($0)?.text }
    if nextOneShot != notifyOnceDone {
      setNotifyOnceDoneList(nextOneShot)
    }
  }
}

/// A notification-worthy change.
struct AttentionEvent: Equatable {
  var key: HostSessionKey
  var kind: WorkspaceNotificationEvent
}

/// Turns successive observations into transitions, like the host's `PushNotifier`: a subject seen for the first
/// time is a baseline (launch, a reconnect), so nothing that already waited alerts again.
struct WorkspaceAttentionTracker {
  static let minimumWorkForDone: TimeInterval = 10

  struct Changes: Equatable {
    var events: [AttentionEvent] = []
    /// Keys that stopped needing the user or disappeared: their delivered notification is stale.
    var resolved: [HostSessionKey] = []
  }

  private(set) var states: [HostSessionKey: SessionState?] = [:]
  private var workingSince: [HostSessionKey: Date] = [:]

  mutating func observe(
    _ subjects: [AttentionSubject],
    at now: Date,
    notifyOnceKeys: Set<HostSessionKey> = []
  ) -> Changes {
    var changes = Changes()
    var next: [HostSessionKey: SessionState?] = [:]
    for subject in subjects where !next.keys.contains(subject.key) {
      next[subject.key] = subject.state
      guard let entry = states[subject.key] else {
        if subject.state == .working {
          workingSince[subject.key] = now
        }
        continue
      }
      let previous = entry
      let minWork: TimeInterval = notifyOnceKeys.contains(subject.key) ? 0 : Self.minimumWorkForDone
      if let kind = Self.event(
        from: previous,
        to: subject.state,
        workedFor: workingSince[subject.key].map { now.timeIntervalSince($0) },
        minimumWork: minWork
      ) {
        changes.events.append(AttentionEvent(key: subject.key, kind: kind))
      }
      if Self.alerting(previous), !Self.alerting(subject.state) {
        changes.resolved.append(subject.key)
      }
      if subject.state == .working {
        if previous != .working {
          workingSince[subject.key] = now
        }
      } else {
        workingSince.removeValue(forKey: subject.key)
      }
    }
    for (key, state) in states where !next.keys.contains(key) {
      workingSince.removeValue(forKey: key)
      if Self.alerting(state) {
        changes.resolved.append(key)
      }
    }
    states = next
    return changes
  }

  static func event(
    from previous: SessionState?,
    to next: SessionState?,
    workedFor: TimeInterval?,
    minimumWork: TimeInterval = minimumWorkForDone
  ) -> WorkspaceNotificationEvent? {
    switch next {
    case .needsYou:
      return previous?.isNeedsYouState == true ? nil : .needsYou
    case .failed:
      return previous == .failed ? nil : .failed
    case .idle, .done, nil:
      guard previous == .working, let workedFor, workedFor >= minimumWork else { return nil }
      return .done
    case .working, .unknown:
      return nil
    }
  }

  static func alerting(_ state: SessionState?) -> Bool {
    state?.isNeedsYouState == true || state == .failed
  }
}
