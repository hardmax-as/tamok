import Foundation
import TamokProtocol

public nonisolated extension NotificationRulesEditor {
  /// Sets or clears (`nil` = inherit) a repository-level notification override.
  static func settingRepoRule(
    _ mode: NotificationScopeMode?,
    for repoPath: String,
    in preferences: NotificationPreferences
  ) -> NotificationPreferences {
    let normalized = NotificationPreferences.normalizedRepoPath(repoPath)
    var updated = preferences.sanitized()
    updated.mutedRepoPaths.removeAll { NotificationPreferences.normalizedRepoPath($0) == normalized }
    if let mode {
      updated.repoRules[normalized] = mode
    } else {
      updated.repoRules.removeValue(forKey: normalized)
    }
    return updated.sanitized()
  }

  /// Sets or clears (`nil` = inherit) a worktree-level notification override.
  static func settingWorktreeRule(
    _ mode: NotificationScopeMode?,
    for worktreePath: String,
    in preferences: NotificationPreferences
  ) -> NotificationPreferences {
    let normalized = NotificationPreferences.normalizedRepoPath(worktreePath)
    var updated = preferences.sanitized()
    if let mode {
      updated.worktreeRules[normalized] = mode
    } else {
      updated.worktreeRules.removeValue(forKey: normalized)
    }
    return updated.sanitized()
  }

  /// Sets or clears (`nil` = inherit) a session/tab-level notification override.
  static func settingSessionRule(
    _ mode: NotificationScopeMode?,
    for sessionId: String,
    in preferences: NotificationPreferences
  ) -> NotificationPreferences {
    var updated = preferences.sanitized()
    updated.mutedSessionIds.removeAll { NotificationPreferences.matchesSessionIdentifier($0, sessionId: sessionId) }
    for key in updated.sessionRules.keys where NotificationPreferences.matchesSessionIdentifier(
      key, sessionId: sessionId
    ) {
      updated.sessionRules.removeValue(forKey: key)
    }
    if let mode {
      updated.sessionRules[sessionId] = mode
    }
    return updated.sanitized()
  }

  /// Arms or disarms one-shot "Ping once when done" for a session/tab.
  static func togglingNotifyOnceDone(
    for sessionId: String,
    in preferences: NotificationPreferences
  ) -> NotificationPreferences {
    var updated = preferences.sanitized()
    let existed = updated.notifyOnceDoneSessionIds.contains {
      NotificationPreferences.matchesSessionIdentifier($0, sessionId: sessionId)
    }
    if existed {
      updated.notifyOnceDoneSessionIds.removeAll {
        NotificationPreferences.matchesSessionIdentifier($0, sessionId: sessionId)
      }
    } else if updated.notifyOnceDoneSessionIds.count < NotificationPreferences.maxMutedEntries {
      updated.notifyOnceDoneSessionIds.append(sessionId)
    }
    return updated.sanitized()
  }

  /// Explicit mode stored on a repository path (including legacy `mutedRepoPaths`).
  static func explicitRepoRule(
    for repoPath: String,
    in preferences: NotificationPreferences
  ) -> NotificationScopeMode? {
    let normalized = NotificationPreferences.normalizedRepoPath(repoPath)
    if let mode = preferences.repoRules[normalized] {
      return mode
    }
    if preferences.mutedRepoPaths.contains(where: { NotificationPreferences.normalizedRepoPath($0) == normalized }) {
      return .muted
    }
    return nil
  }

  /// Explicit mode stored on a worktree path.
  static func explicitWorktreeRule(
    for worktreePath: String,
    in preferences: NotificationPreferences
  ) -> NotificationScopeMode? {
    preferences.worktreeRules[NotificationPreferences.normalizedRepoPath(worktreePath)]
  }

  /// Explicit mode stored on a session ID (including suffix match & legacy `mutedSessionIds`).
  static func explicitSessionRule(
    for sessionId: String,
    in preferences: NotificationPreferences
  ) -> NotificationScopeMode? {
    if let exact = preferences.sessionRules[sessionId] {
      return exact
    }
    if let matched = preferences.sessionRules.first(where: {
      NotificationPreferences.matchesSessionIdentifier($0.key, sessionId: sessionId)
    })?.value {
      return matched
    }
    if preferences.mutedSessionIds.contains(where: {
      NotificationPreferences.matchesSessionIdentifier($0, sessionId: sessionId)
    }) {
      return .muted
    }
    return nil
  }

  /// True when one-shot "Ping once when done" is armed for `sessionId`.
  static func isNotifyOnceDoneArmed(
    for sessionId: String,
    in preferences: NotificationPreferences
  ) -> Bool {
    preferences.notifyOnceDoneSessionIds.contains {
      NotificationPreferences.matchesSessionIdentifier($0, sessionId: sessionId)
    }
  }

  /// Resolves the winning explicit rule across `session -> worktree -> repo`, or nil when inheriting global defaults.
  static func effectiveRule(
    sessionId: String?,
    worktreePath: String?,
    repoPath: String?,
    in preferences: NotificationPreferences
  ) -> (mode: NotificationScopeMode, source: NotificationRuleScope)? {
    if let sessionId, let mode = explicitSessionRule(for: sessionId, in: preferences) {
      return (mode, .session)
    }
    if let worktreePath, let mode = NotificationPreferences.bestPathRule(
      for: worktreePath, in: preferences.worktreeRules
    ) {
      return (mode, .worktree)
    }
    let repoCandidate = repoPath ?? worktreePath
    if let repoCandidate {
      if let mode = NotificationPreferences.bestPathRule(for: repoCandidate, in: preferences.repoRules) {
        return (mode, .repo)
      }
      if preferences.mutedRepoPaths.contains(where: {
        NotificationPreferences.matchesPathPrefix($0, targetPath: repoCandidate)
      }) {
        return (.muted, .repo)
      }
    }
    if let worktreePath, worktreePath != repoCandidate {
      if let mode = NotificationPreferences.bestPathRule(for: worktreePath, in: preferences.repoRules) {
        return (mode, .repo)
      }
      if preferences.mutedRepoPaths.contains(where: {
        NotificationPreferences.matchesPathPrefix($0, targetPath: worktreePath)
      }) {
        return (.muted, .repo)
      }
    }
    return nil
  }
}
