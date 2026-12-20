import Foundation
import TamokProtocol

/// The level at which an explicit notification rule is attached.
public nonisolated enum NotificationRuleScope: String, Sendable, Equatable, Hashable {
  case session
  case worktree
  case repo
}

/// Pure helpers for Keep Awake (`TAM-243`) and Notification Rules (`TAM-255`) settings UI.
/// Shared by iOS and macOS clients so mutation logic and labels are unit-tested in `TamokClientTests`.
public nonisolated enum NotificationRulesEditor {
  /// Builds the `SettingChange` for updating `KeepAwakeMode`.
  public static func keepAwakeChange(_ mode: KeepAwakeMode) -> SettingChange {
    SettingChange(key: HostSettingKey.keepAwakeMode, value: .string(mode.rawValue))
  }

  /// Builds the `SettingChange` for updating `NotificationPreferences`.
  public static func preferencesChange(_ preferences: NotificationPreferences) -> SettingChange? {
    guard let encoded = preferences.sanitized().encodedSettingValue() else { return nil }
    return SettingChange(key: HostSettingKey.notificationPreferences, value: .string(encoded))
  }

  /// Concise summary shown on the "Notification Rules" row in Host Settings.
  public static func summary(for preferences: NotificationPreferences) -> String {
    let mutedOnly = preferences.mutedSessionIds.count + preferences.mutedRepoPaths.count
    let scopedRules = preferences.repoRules.count + preferences.worktreeRules.count + preferences.sessionRules.count
    let oneShots = preferences.notifyOnceDoneSessionIds.count
    if scopedRules == 0, oneShots == 0 {
      guard mutedOnly > 0 else { return preferences.tier.title }
      return "\(preferences.tier.title) · \(mutedOnly) muted"
    }
    var parts = [preferences.tier.title]
    let totalRules = scopedRules
      + preferences.mutedSessionIds.count { preferences.sessionRules[$0] == nil }
      + preferences.mutedRepoPaths.count { preferences.repoRules[$0] == nil }
    if totalRules > 0 {
      parts.append(totalRules == 1 ? "1 rule" : "\(totalRules) rules")
    }
    if oneShots > 0 {
      parts.append(oneShots == 1 ? "1 ping" : "\(oneShots) pings")
    }
    return parts.joined(separator: " · ")
  }

  /// Human-readable label for a minimum Done duration choice (`0`, `60`, `300`, `900`).
  public static func minimumDoneLabel(_ seconds: Int) -> String {
    switch seconds {
    case ...0: "Any"
    case 60: "1 min"
    case let value where value % 60 == 0: "\(value / 60) min"
    default: "\(seconds) s"
    }
  }

  /// Normalizes `NotificationPreferences.minimumDoneSeconds` for picker bindings (`0` = Any).
  public static func pickerDuration(for preferences: NotificationPreferences) -> Int {
    let value = preferences.minimumDoneSeconds ?? 0
    return NotificationPreferences.minimumDoneDurationChoices.contains(value) ? value : 0
  }

  /// Returns updated preferences with `sessionId` added to or removed from `mutedSessionIds`.
  public static func togglingMutedSession(
    _ sessionId: String,
    in preferences: NotificationPreferences
  ) -> NotificationPreferences {
    var updated = preferences.sanitized()
    if let index = updated.mutedSessionIds.firstIndex(of: sessionId) {
      updated.mutedSessionIds.remove(at: index)
      if updated.sessionRules[sessionId] == .muted {
        updated.sessionRules.removeValue(forKey: sessionId)
      }
    } else if updated.mutedSessionIds.count < NotificationPreferences.maxMutedEntries {
      updated.mutedSessionIds.append(sessionId)
    }
    return updated.sanitized()
  }

  /// Returns updated preferences with `repoPath` added to or removed from `mutedRepoPaths`.
  public static func togglingMutedRepo(
    _ repoPath: String,
    in preferences: NotificationPreferences
  ) -> NotificationPreferences {
    let normalized = NotificationPreferences.normalizedRepoPath(repoPath)
    var updated = preferences.sanitized()
    if let index = updated.mutedRepoPaths.firstIndex(of: normalized) {
      updated.mutedRepoPaths.remove(at: index)
      if updated.repoRules[normalized] == .muted {
        updated.repoRules.removeValue(forKey: normalized)
      }
    } else if updated.mutedRepoPaths.count < NotificationPreferences.maxMutedEntries {
      updated.mutedRepoPaths.append(normalized)
    }
    return updated.sanitized()
  }

  /// Short display name for a muted repository path.
  public static func repoDisplayName(_ path: String) -> String {
    let normalized = NotificationPreferences.normalizedRepoPath(path)
    let component = URL(fileURLWithPath: normalized).lastPathComponent
    return component.isEmpty ? normalized : component
  }

  /// Extracts plain session IDs pinned for `hostId` from the app's `StoredSet` (`<hostId>/<sessionId>`),
  /// sorted deterministically and capped to `NotificationPreferences.maxMutedEntries`.
  public static func pinnedSessionIds(from storedPinned: String, hostId: String) -> [String] {
    let matched = StoredSet.decode(storedPinned).compactMap { entry -> String? in
      guard let key = HostSessionKey(entry), key.hostId == hostId else { return nil }
      return key.sessionId
    }
    return Array(Set(matched).sorted().prefix(NotificationPreferences.maxMutedEntries))
  }

  /// Attaches `hostId`'s ordinary pinned session IDs from `storedPinned` onto `preferences`.
  public static func syncingPinnedSessions(
    from storedPinned: String,
    hostId: String,
    in preferences: NotificationPreferences
  ) -> NotificationPreferences {
    var updated = preferences.sanitized()
    updated.pinnedSessionIds = pinnedSessionIds(from: storedPinned, hostId: hostId)
    return updated.sanitized()
  }

  /// Returns an `updateSettings` change only when `current` uses `.pinnedOnly` and its synced pin list differs.
  public static func pinnedSyncChangeIfNeeded(
    storedPinned: String,
    hostId: String,
    current: NotificationPreferences?
  ) -> SettingChange? {
    guard let current, current.tier == .pinnedOnly else { return nil }
    let desired = pinnedSessionIds(from: storedPinned, hostId: hostId)
    guard current.pinnedSessionIds != desired else { return nil }
    var updated = current.sanitized()
    updated.pinnedSessionIds = desired
    return preferencesChange(updated)
  }
}
