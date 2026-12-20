import Foundation

// MARK: - Host Keep Awake (TAM-243)

/// Whether the Mac host holds a `PreventUserIdleSystemSleep` power assertion while running (`TAM-243`).
/// The display may still lock and sleep while the CPU, network, Tailscale, and coding agents stay awake.
public enum KeepAwakeMode: String, Codable, Sendable, CaseIterable, Equatable, Hashable {
  case off
  case whileWorking
  case always

  public static let `default`: KeepAwakeMode = .off

  public var title: String {
    switch self {
    case .off: "Off"
    case .whileWorking: "While Working"
    case .always: "Always"
    }
  }

  public var detail: String {
    switch self {
    case .off: "Allow normal macOS sleep."
    case .whileWorking: "Keep the Mac awake while any agent is working. The screen can still lock."
    case .always: "Keep the Mac awake whenever the host is running. The screen can still lock."
    }
  }
}

// MARK: - Granular Notification Tiers & Mute (TAM-255)

/// Which events from a host may trigger push notifications (`TAM-255`).
public enum NotificationTier: String, Codable, Sendable, CaseIterable, Equatable, Hashable {
  case all
  case needsYouOnly
  case pinnedOnly

  public var title: String {
    switch self {
    case .all: "All"
    case .needsYouOnly: "Needs you only"
    case .pinnedOnly: "Pinned only"
    }
  }

  public var detail: String {
    switch self {
    case .all: "Approvals, questions, failures, and opted-in Done or CI alerts."
    case .needsYouOnly: "Only approvals, questions, and failures that need your input."
    case .pinnedOnly: "Only notifications for pinned sessions."
    }
  }
}

/// APNs delivery priority for a notification category (`TAM-255`).
public enum NotificationDeliveryPriority: String, Codable, Sendable, CaseIterable, Equatable, Hashable {
  case timeSensitive
  case active
  case passive
  case silent

  public static let approvalChoices: [NotificationDeliveryPriority] = [.timeSensitive, .active, .passive]
  public static let doneChoices: [NotificationDeliveryPriority] = [.active, .passive, .silent]

  public var title: String {
    switch self {
    case .timeSensitive: "Time Sensitive"
    case .active: "Active"
    case .passive: "Passive"
    case .silent: "Silent"
    }
  }

  /// The APNs `aps.interruption-level` value, or nil when `.silent` suppresses delivery.
  public var interruptionLevel: String? {
    switch self {
    case .timeSensitive: "time-sensitive"
    case .active: "active"
    case .passive: "passive"
    case .silent: nil
    }
  }
}

/// Host-enforced notification routing rules (`TAM-255`): tier preset, per-event priority,
/// minimum working duration before Done alerts, legacy mute lists, and hierarchical
/// repo / worktree / session overrides plus one-shot "Ping once when done" targets.
public struct NotificationPreferences: Codable, Sendable, Equatable, Hashable {
  public static let maxMutedEntries = 200
  public static let maxMutedIdentifierLength = 512
  public static let minimumDoneDurationChoices = [0, 60, 300, 900]
  public static let maxMinimumDoneSeconds = 86400
  public static let maxEncodedBytes = 64 * 1024

  public static let `default` = NotificationPreferences()

  public var tier: NotificationTier
  public var approvalPriority: NotificationDeliveryPriority
  public var donePriority: NotificationDeliveryPriority
  /// Optional minimum seconds of work before a Done push fires (`nil` or `0` keeps the host default).
  public var minimumDoneSeconds: Int?
  public var mutedSessionIds: [String]
  public var mutedRepoPaths: [String]
  /// Optional host-scoped pinned session IDs synced from the client for `.pinnedOnly` (`TAM-255`).
  /// `nil` preserves legacy/group-store fallback; non-nil is authoritative for this host.
  public var pinnedSessionIds: [String]?
  /// Per-repository notification overrides keyed by normalized repository root path.
  public var repoRules: [String: NotificationScopeMode]
  /// Per-worktree notification overrides keyed by normalized worktree checkout path.
  public var worktreeRules: [String: NotificationScopeMode]
  /// Per-session/tab notification overrides keyed by session ID (or raw rosta/mux session name).
  public var sessionRules: [String: NotificationScopeMode]
  /// Sessions armed for a single Done alert regardless of global Done/tier/mute settings; cleared on delivery.
  public var notifyOnceDoneSessionIds: [String]

  public init(
    tier: NotificationTier = .all,
    approvalPriority: NotificationDeliveryPriority = .timeSensitive,
    donePriority: NotificationDeliveryPriority = .active,
    minimumDoneSeconds: Int? = nil,
    mutedSessionIds: [String] = [],
    mutedRepoPaths: [String] = [],
    pinnedSessionIds: [String]? = nil,
    repoRules: [String: NotificationScopeMode] = [:],
    worktreeRules: [String: NotificationScopeMode] = [:],
    sessionRules: [String: NotificationScopeMode] = [:],
    notifyOnceDoneSessionIds: [String] = []
  ) {
    self.tier = tier
    self.approvalPriority = approvalPriority
    self.donePriority = donePriority
    self.minimumDoneSeconds = minimumDoneSeconds
    self.mutedSessionIds = mutedSessionIds
    self.mutedRepoPaths = mutedRepoPaths
    self.pinnedSessionIds = pinnedSessionIds
    self.repoRules = repoRules
    self.worktreeRules = worktreeRules
    self.sessionRules = sessionRules
    self.notifyOnceDoneSessionIds = notifyOnceDoneSessionIds
  }

  private enum CodingKeys: String, CodingKey {
    case tier
    case approvalPriority
    case donePriority
    case minimumDoneSeconds
    case mutedSessionIds
    case mutedRepoPaths
    case pinnedSessionIds
    case repoRules
    case worktreeRules
    case sessionRules
    case notifyOnceDoneSessionIds
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    tier = try container.decodeIfPresent(NotificationTier.self, forKey: .tier) ?? .all
    approvalPriority = try container.decodeIfPresent(NotificationDeliveryPriority.self, forKey: .approvalPriority)
      ?? .timeSensitive
    donePriority = try container.decodeIfPresent(NotificationDeliveryPriority.self, forKey: .donePriority) ?? .active
    minimumDoneSeconds = try container.decodeIfPresent(Int.self, forKey: .minimumDoneSeconds)
    mutedSessionIds = try container.decodeIfPresent([String].self, forKey: .mutedSessionIds) ?? []
    mutedRepoPaths = try container.decodeIfPresent([String].self, forKey: .mutedRepoPaths) ?? []
    pinnedSessionIds = try container.decodeIfPresent([String].self, forKey: .pinnedSessionIds)
    repoRules = try container.decodeIfPresent([String: NotificationScopeMode].self, forKey: .repoRules) ?? [:]
    worktreeRules = try container.decodeIfPresent([String: NotificationScopeMode].self, forKey: .worktreeRules) ?? [:]
    sessionRules = try container.decodeIfPresent([String: NotificationScopeMode].self, forKey: .sessionRules) ?? [:]
    notifyOnceDoneSessionIds = try container.decodeIfPresent([String].self, forKey: .notifyOnceDoneSessionIds) ?? []
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(tier, forKey: .tier)
    try container.encode(approvalPriority, forKey: .approvalPriority)
    try container.encode(donePriority, forKey: .donePriority)
    try container.encodeIfPresent(minimumDoneSeconds, forKey: .minimumDoneSeconds)
    try container.encode(mutedSessionIds, forKey: .mutedSessionIds)
    try container.encode(mutedRepoPaths, forKey: .mutedRepoPaths)
    try container.encodeIfPresent(pinnedSessionIds, forKey: .pinnedSessionIds)
    if !repoRules.isEmpty {
      try container.encode(repoRules, forKey: .repoRules)
    }
    if !worktreeRules.isEmpty {
      try container.encode(worktreeRules, forKey: .worktreeRules)
    }
    if !sessionRules.isEmpty {
      try container.encode(sessionRules, forKey: .sessionRules)
    }
    if !notifyOnceDoneSessionIds.isEmpty {
      try container.encode(notifyOnceDoneSessionIds, forKey: .notifyOnceDoneSessionIds)
    }
  }

  /// Caps lists, strips control characters and whitespace, deduplicates, and normalizes repo/worktree paths.
  public func sanitized() -> NotificationPreferences {
    let normalizedSeconds: Int? = if let seconds = minimumDoneSeconds, seconds > 0 {
      min(seconds, Self.maxMinimumDoneSeconds)
    } else {
      nil
    }
    return NotificationPreferences(
      tier: tier,
      approvalPriority: approvalPriority,
      donePriority: donePriority,
      minimumDoneSeconds: normalizedSeconds,
      mutedSessionIds: Self.sanitizeList(mutedSessionIds, trimTrailingSlashes: false),
      mutedRepoPaths: Self.sanitizeList(mutedRepoPaths, trimTrailingSlashes: true),
      pinnedSessionIds: pinnedSessionIds.map { Self.sanitizeList($0, trimTrailingSlashes: false) },
      repoRules: Self.sanitizeRuleMap(repoRules, trimTrailingSlashes: true),
      worktreeRules: Self.sanitizeRuleMap(worktreeRules, trimTrailingSlashes: true),
      sessionRules: Self.sanitizeRuleMap(sessionRules, trimTrailingSlashes: false),
      notifyOnceDoneSessionIds: Self.sanitizeList(notifyOnceDoneSessionIds, trimTrailingSlashes: false)
    )
  }

  /// Canonical JSON string for `SettingChange(key: HostSettingKey.notificationPreferences, value: .string(...))`.
  public func encodedSettingValue() -> String? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    guard let data = try? encoder.encode(sanitized()), data.count <= Self.maxEncodedBytes else { return nil }
    return String(data: data, encoding: .utf8)
  }

  /// Strict validation for incoming settings writes: rejects malformed JSON, out-of-range duration,
  /// oversized mute/rule lists, empty entries, or control characters.
  public static func validateSettingValue(_ text: String) -> NotificationPreferences? {
    let data = Data(text.utf8)
    guard !data.isEmpty, data.count <= maxEncodedBytes,
          let raw = try? JSONDecoder().decode(NotificationPreferences.self, from: data)
    else { return nil }
    if let seconds = raw.minimumDoneSeconds, !(0 ... maxMinimumDoneSeconds).contains(seconds) {
      return nil
    }
    guard raw.mutedSessionIds.count <= maxMutedEntries,
          raw.mutedRepoPaths.count <= maxMutedEntries,
          (raw.pinnedSessionIds?.count ?? 0) <= maxMutedEntries,
          raw.repoRules.count <= maxMutedEntries,
          raw.worktreeRules.count <= maxMutedEntries,
          raw.sessionRules.count <= maxMutedEntries,
          raw.notifyOnceDoneSessionIds.count <= maxMutedEntries,
          raw.mutedSessionIds.allSatisfy(isValidIdentifier),
          raw.mutedRepoPaths.allSatisfy(isValidIdentifier),
          raw.pinnedSessionIds?.allSatisfy(isValidIdentifier) ?? true,
          raw.repoRules.keys.allSatisfy(isValidIdentifier),
          raw.worktreeRules.keys.allSatisfy(isValidIdentifier),
          raw.sessionRules.keys.allSatisfy(isValidIdentifier),
          raw.notifyOnceDoneSessionIds.allSatisfy(isValidIdentifier)
    else { return nil }
    return raw.sanitized()
  }

  /// Normalizes a repo or worktree path for matching (trims whitespace and trailing `/` except `"/"`).
  public static func normalizedRepoPath(_ path: String) -> String {
    var trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
    while trimmed.count > 1, trimmed.hasSuffix("/") {
      trimmed.removeLast()
    }
    return trimmed
  }

  private static func isValidIdentifier(_ text: String) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return !trimmed.isEmpty && trimmed.count <= maxMutedIdentifierLength
      && !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
  }

  private static func sanitizeList(_ items: [String], trimTrailingSlashes: Bool) -> [String] {
    var seen: Set<String> = []
    var result: [String] = []
    for item in items {
      var trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimTrailingSlashes {
        trimmed = normalizedRepoPath(trimmed)
      }
      guard !trimmed.isEmpty,
            !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
      else { continue }
      let capped = String(trimmed.prefix(maxMutedIdentifierLength))
      if seen.insert(capped).inserted {
        result.append(capped)
        if result.count == maxMutedEntries {
          break
        }
      }
    }
    return result
  }

  private static func sanitizeRuleMap(
    _ map: [String: NotificationScopeMode],
    trimTrailingSlashes: Bool
  ) -> [String: NotificationScopeMode] {
    var result: [String: NotificationScopeMode] = [:]
    for key in map.keys.sorted() {
      guard let mode = map[key] else { continue }
      var trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimTrailingSlashes {
        trimmed = normalizedRepoPath(trimmed)
      }
      guard !trimmed.isEmpty,
            !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
      else { continue }
      let capped = String(trimmed.prefix(maxMutedIdentifierLength))
      if result[capped] == nil, result.count < maxMutedEntries {
        result[capped] = mode
      }
    }
    return result
  }
}

extension HostSettings {
  mutating func applyExtendedString(_ value: String, to key: String) -> Bool {
    switch key {
    case HostSettingKey.keepAwakeMode:
      guard let mode = KeepAwakeMode(rawValue: value) else { return false }
      keepAwakeMode = mode
      return true
    case HostSettingKey.notificationPreferences:
      guard let preferences = NotificationPreferences.validateSettingValue(value) else { return false }
      notificationPreferences = preferences
      return true
    default:
      return false
    }
  }
}
