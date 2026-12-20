#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

/// Persisted local state for host automations (`~/.config/tamok/automations.json`).
public struct AutomationStoreState: Codable, Equatable, Sendable {
  public var rules: [AutomationRule]
  public var recentRuns: [AutomationRunRecord]
  public var seenEventIDsByRule: [String: [String]]
  public var lastFiredAtByRule: [String: Date]

  public init(
    rules: [AutomationRule] = [],
    recentRuns: [AutomationRunRecord] = [],
    seenEventIDsByRule: [String: [String]] = [:],
    lastFiredAtByRule: [String: Date] = [:]
  ) {
    self.rules = rules
    self.recentRuns = recentRuns
    self.seenEventIDsByRule = seenEventIDsByRule
    self.lastFiredAtByRule = lastFiredAtByRule
  }
}

/// Errors returned by `AutomationStore` and `AutomationScheduler`.
public enum AutomationStoreError: Error, Equatable, Sendable {
  case validation(AutomationValidationError)
  case notFound(String)
  case storage(String)

  public var message: String {
    switch self {
    case let .validation(error): error.message
    case let .notFound(id): "No automation rule with id '\(id)'."
    case let .storage(reason): reason
    }
  }
}

/// Persists automation rules, bounded run history, and watcher deduplication cursors atomically at mode 0600.
public actor AutomationStore {
  public static let maxFileBytes = 1024 * 1024
  public static let maxSeenEventsPerRule = 500

  public let fileURL: URL
  private var cached: AutomationStoreState?

  public init(fileURL: URL = AutomationStore.defaultFileURL()) {
    self.fileURL = fileURL
  }

  /// Canonical storage path: `dataDirectory/automations.json`, or `TAMOK_AUTOMATIONS_FILE` when explicitly set
  /// outside fixture mode.
  public static func fileURL(
    in dataDirectory: URL,
    fixtures: Bool = false,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> URL {
    if !fixtures, let override = environment["TAMOK_AUTOMATIONS_FILE"], !override.isEmpty {
      return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
    }
    return dataDirectory.appending(path: "automations.json")
  }

  /// Resolves `automations.json` inside `HostConfig.defaultDataDirectory`, respecting `TAMOK_AUTOMATIONS_FILE`.
  public static func defaultFileURL(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> URL {
    if let override = environment["TAMOK_AUTOMATIONS_FILE"], !override.isEmpty {
      return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
    }
    let directory = (try? HostConfig.defaultDataDirectory(environment: environment))
      ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/Tamok")
    return directory.appending(path: "automations.json")
  }

  public func load() throws -> AutomationStoreState {
    if let cached {
      return cached
    }
    var info = stat()
    let loaded: AutomationStoreState
    if lstat(fileURL.path, &info) == 0 {
      guard info.st_mode & S_IFMT == S_IFREG,
            let data = BoundedFile.whole(fileURL.path, maxBytes: Self.maxFileBytes),
            let decoded = try? WireCoding.decoder().decode(AutomationStoreState.self, from: data)
      else {
        throw AutomationStoreError.storage("Could not read automations store safely.")
      }
      loaded = sanitize(decoded)
    } else {
      guard errno == ENOENT else {
        throw AutomationStoreError.storage("Could not inspect automations store.")
      }
      loaded = AutomationStoreState()
    }
    cached = loaded
    return loaded
  }

  public func upsertRule(_ rule: AutomationRule) throws -> (rule: AutomationRule, state: AutomationStoreState) {
    let clean: AutomationRule
    do {
      clean = try AutomationSafety.validatedRule(rule)
    } catch {
      throw AutomationStoreError.validation(error)
    }
    var state = try load()
    if let index = state.rules.firstIndex(where: { $0.id == clean.id }) {
      state.rules[index] = clean
    } else {
      guard state.rules.count < AutomationLimits.maxRules else {
        throw AutomationStoreError.validation(.tooManyRules)
      }
      state.rules.append(clean)
    }
    try save(state)
    return (clean, state)
  }

  public func deleteRule(id: String) throws -> AutomationStoreState {
    var state = try load()
    guard let index = state.rules.firstIndex(where: { $0.id == id }) else {
      throw AutomationStoreError.notFound(id)
    }
    state.rules.remove(at: index)
    state.seenEventIDsByRule.removeValue(forKey: id)
    state.lastFiredAtByRule.removeValue(forKey: id)
    try save(state)
    return state
  }

  public func toggleRule(id: String, enabled: Bool) throws -> (rule: AutomationRule, state: AutomationStoreState) {
    var state = try load()
    guard let index = state.rules.firstIndex(where: { $0.id == id }) else {
      throw AutomationStoreError.notFound(id)
    }
    state.rules[index].enabled = enabled
    let updated = state.rules[index]
    try save(state)
    return (updated, state)
  }

  public func recordRun(_ record: AutomationRunRecord) throws -> AutomationStoreState {
    var state = try load()
    let clean = AutomationRunRecord(
      id: String(record.id.prefix(AutomationLimits.maxRuleIDCharacters)),
      ruleId: String(record.ruleId.prefix(AutomationLimits.maxRuleIDCharacters)),
      startedAt: record.startedAt,
      outcome: record.outcome,
      sessionId: record.sessionId.map { String($0.prefix(256)) },
      worktreeBranch: record.worktreeBranch.map { String($0.prefix(AutomationLimits.maxBranchBytes)) },
      summary: AutomationSafety.sanitizeUntrustedText(
        record.summary, maxCharacters: AutomationLimits.maxSummaryCharacters
      )
    )
    state.recentRuns.insert(clean, at: 0)
    if state.recentRuns.count > AutomationLimits.maxRecentRuns {
      state.recentRuns = Array(state.recentRuns.prefix(AutomationLimits.maxRecentRuns))
    }
    try save(state)
    return state
  }

  public func seenEventIDs(for ruleId: String) throws -> Set<String> {
    let state = try load()
    return Set(state.seenEventIDsByRule[ruleId] ?? [])
  }

  public func markSeenEventIDs(_ ids: [String], for ruleId: String) throws {
    guard !ids.isEmpty else { return }
    var state = try load()
    var existing = state.seenEventIDsByRule[ruleId] ?? []
    var set = Set(existing)
    for id in ids where !id.isEmpty && set.insert(id).inserted {
      existing.append(String(id.prefix(256)))
    }
    if existing.count > Self.maxSeenEventsPerRule {
      existing = Array(existing.suffix(Self.maxSeenEventsPerRule))
    }
    state.seenEventIDsByRule[ruleId] = existing
    try save(state)
  }

  public func lastFiredAt(for ruleId: String) throws -> Date? {
    try load().lastFiredAtByRule[ruleId]
  }

  public func setLastFiredAt(_ date: Date, for ruleId: String) throws {
    var state = try load()
    state.lastFiredAtByRule[ruleId] = date
    try save(state)
  }

  private func save(_ state: AutomationStoreState) throws {
    do {
      let data = try WireCoding.encoder().encode(state)
      try SecureFile.write(data, to: fileURL)
      cached = state
    } catch {
      throw AutomationStoreError.storage("Could not save automations store.")
    }
  }

  private func sanitize(_ raw: AutomationStoreState) -> AutomationStoreState {
    var seen = Set<String>()
    var validRules: [AutomationRule] = []
    for rule in raw.rules.prefix(AutomationLimits.maxRules) {
      if let clean = try? AutomationSafety.validatedRule(rule), seen.insert(clean.id).inserted {
        validRules.append(clean)
      }
    }
    let runs = Array(raw.recentRuns.prefix(AutomationLimits.maxRecentRuns))
    let seenByRule = raw.seenEventIDsByRule.mapValues { Array($0.suffix(Self.maxSeenEventsPerRule)) }
    return AutomationStoreState(
      rules: validRules,
      recentRuns: runs,
      seenEventIDsByRule: seenByRule,
      lastFiredAtByRule: raw.lastFiredAtByRule
    )
  }
}
