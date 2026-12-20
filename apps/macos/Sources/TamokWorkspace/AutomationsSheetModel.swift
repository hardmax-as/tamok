import Darwin
import Foundation
import Observation
import TamokProtocol

/// Trigger choice in the macOS Automations sheet (`TAM-249`).
nonisolated enum MacAutomationTriggerKind: String, CaseIterable, Equatable, Sendable {
  case interval
  case daily
  case prReviewComments
  case ciFailure

  var title: String {
    switch self {
    case .interval: "Interval"
    case .daily: "Daily time"
    case .prReviewComments: "PR review comments (gh)"
    case .ciFailure: "CI failures (gh)"
    }
  }
}

/// Backend operations for `AutomationsSheet`, injectable for deterministic tests.
nonisolated struct AutomationsSheetBackend: Sendable {
  var load: @Sendable () async -> AutomationsSnapshot?
  var save: @Sendable (AutomationRule) async -> AutomationRuleUpsertResponse?
  var toggle: @Sendable (String, Bool) async -> AutomationRuleUpsertResponse?
  var delete: @Sendable (String) async -> AutomationDeleteResponse?
  var runNow: @Sendable (String) async -> AutomationRunResponse?

  static func bundledHelper(helper: URL, dataDirectory: URL) -> AutomationsSheetBackend {
    AutomationsSheetBackend(
      load: {
        await runJSON(helper: helper, dataDirectory: dataDirectory, args: ["automations", "status", "--json"])
          ?? readFallbackSnapshot(dataDirectory: dataDirectory)
      },
      save: { rule in
        await runJSON(helper: helper, dataDirectory: dataDirectory, args: addArguments(for: rule))
      },
      toggle: { id, enabled in
        let verb = enabled ? "enable" : "disable"
        return await runJSON(helper: helper, dataDirectory: dataDirectory, args: ["automations", verb, id, "--json"])
      },
      delete: { id in
        await runJSON(helper: helper, dataDirectory: dataDirectory, args: ["automations", "delete", id, "--json"])
      },
      runNow: { id in
        await runJSON(
          helper: helper, dataDirectory: dataDirectory,
          args: ["automations", "run-now", id, "--json"], timeout: .seconds(30)
        )
      }
    )
  }

  static func addArguments(for rule: AutomationRule) -> [String] {
    var args = [
      "automations", "add",
      "--id", rule.id,
      "--name", rule.name,
      "--repo", rule.repoPath,
      "--agent", rule.agentKind.rawValue,
      "--template", rule.template.rawValue,
      "--quota", String(rule.weeklyQuotaPausePercent),
      "--group", rule.inboxGroup,
    ]
    switch rule.trigger {
    case let .intervalMinutes(minutes):
      args += ["--interval", String(minutes)]
    case let .dailyAt(hour, minute):
      let h = hour < 10 ? "0\(hour)" : "\(hour)"
      let m = minute < 10 ? "0\(minute)" : "\(minute)"
      args += ["--daily", "\(h):\(m)"]
    case .prReviewComments:
      args.append("--pr-comments")
    case .ciFailure:
      args.append("--ci-failure")
    }
    if let prompt = rule.customPrompt, !prompt.isEmpty {
      args += ["--prompt", prompt]
    }
    if !rule.enabled {
      args.append("--disabled")
    }
    args.append("--json")
    return args
  }

  @concurrent private static func runJSON<T: Decodable>(
    helper: URL, dataDirectory: URL, args: [String], timeout: Duration = .seconds(5)
  ) async -> T? {
    var env = ProcessInfo.processInfo.environment
    env["TAMOK_DATA_DIR"] = dataDirectory.path
    guard let data = LocalCommand.read(helper.path, args, environment: env, timeout: timeout) else { return nil }
    return try? WireCoding.decoder().decode(T.self, from: data)
  }

  static let maxFallbackBytes = 1024 * 1024

  static func fallbackFileURL(
    in dataDirectory: URL,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> URL {
    if let override = environment["TAMOK_AUTOMATIONS_FILE"], !override.isEmpty {
      return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
    }
    return dataDirectory.appending(path: "automations.json")
  }

  static func readFallbackSnapshot(
    dataDirectory: URL,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> AutomationsSnapshot? {
    let url = fallbackFileURL(in: dataDirectory, environment: environment)
    var info = stat()
    guard lstat(url.path, &info) == 0 else {
      return errno == ENOENT ? AutomationsSnapshot() : nil
    }
    guard info.st_mode & S_IFMT == S_IFREG, info.st_size <= Int64(maxFallbackBytes),
          let handle = try? FileHandle(forReadingFrom: url)
    else { return nil }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount: maxFallbackBytes + 1),
          data.count <= maxFallbackBytes,
          let stored = try? WireCoding.decoder().decode(StoredFile.self, from: data)
    else { return nil }
    return AutomationsSnapshot(rules: stored.rules, recentRuns: stored.recentRuns)
  }

  private struct StoredFile: Decodable {
    var rules: [AutomationRule] = []
    var recentRuns: [AutomationRunRecord] = []
  }
}

/// Observable state for the macOS Automations management sheet (`TAM-249`).
@Observable
final class AutomationsSheetModel {
  private let backend: AutomationsSheetBackend

  private(set) var snapshot = AutomationsSnapshot()
  private(set) var busy = false
  private(set) var runningRuleID: String?
  private(set) var errorMessage: String?

  var draftName = AutomationTemplate.prReview.title
  var draftRepoPath = ""
  var draftAgent: StartAgent = .claude
  var draftTemplate: AutomationTemplate = .prReview
  var draftTrigger: MacAutomationTriggerKind = .prReviewComments
  var draftIntervalMinutes = 60
  var draftDailyHour = 9
  var draftDailyMinute = 0
  var draftQuotaPausePercent = AutomationLimits.defaultWeeklyQuotaPausePercent
  var draftPrompt = ""

  init(backend: AutomationsSheetBackend) {
    self.backend = backend
  }

  var quotaSummary: String {
    let usage = snapshot.weeklyPercentUsed.map { "\(Int($0.rounded()))% weekly usage" } ?? "Weekly usage not reported"
    return snapshot.quotaGuardPaused ? "Paused by 80% Quota Guard (\(usage))" : "Quota Guard Ready (\(usage))"
  }

  func selectTemplate(_ template: AutomationTemplate) {
    draftTemplate = template
    if draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      || AutomationTemplate.allCases.map(\.title).contains(draftName)
    {
      draftName = template.title
    }
    switch template {
    case .prReview: draftTrigger = .prReviewComments
    case .bugReproduction: draftTrigger = .ciFailure
    case .dailyDigest: draftTrigger = .daily
    case .custom: draftTrigger = .interval
    }
  }

  func refresh() async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    if let loaded = await backend.load() {
      snapshot = loaded
      errorMessage = nil
    } else {
      errorMessage = "Could not load automations from tamok-host."
    }
  }

  func addRule() async -> Bool {
    guard !busy else { return false }
    let repo = draftRepoPath.trimmingCharacters(in: .whitespacesAndNewlines)
    let trigger: AutomationTrigger = switch draftTrigger {
    case .interval: .intervalMinutes(draftIntervalMinutes)
    case .daily: .dailyAt(hour: draftDailyHour, minute: draftDailyMinute)
    case .prReviewComments: .prReviewComments(repoPath: repo)
    case .ciFailure: .ciFailure(repoPath: repo)
    }
    let prompt = draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
    let candidate = AutomationRule(
      id: "auto-\(UUID().uuidString.prefix(8).lowercased())",
      name: draftName,
      enabled: true,
      repoPath: repo,
      agentKind: draftAgent,
      template: draftTemplate,
      trigger: trigger,
      customPrompt: prompt.isEmpty ? nil : prompt,
      weeklyQuotaPausePercent: min(
        max(draftQuotaPausePercent, AutomationLimits.minWeeklyQuotaPausePercent),
        AutomationLimits.maxWeeklyQuotaPausePercent
      ),
      inboxGroup: AutomationLimits.defaultInboxGroup
    )
    let validated: AutomationRule
    do {
      validated = try AutomationSafety.validatedRule(candidate)
    } catch {
      errorMessage = error.message
      return false
    }
    busy = true
    defer { busy = false }
    guard let response = await backend.save(validated) else {
      errorMessage = "Could not save automation rule."
      return false
    }
    snapshot = response.snapshot
    draftPrompt = ""
    errorMessage = nil
    return true
  }

  func toggle(rule: AutomationRule, enabled: Bool) async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    guard let response = await backend.toggle(rule.id, enabled) else {
      errorMessage = "Could not update automation state."
      return
    }
    snapshot = response.snapshot
    errorMessage = nil
  }

  func delete(ruleId: String) async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    guard let response = await backend.delete(ruleId) else {
      errorMessage = "Could not delete automation rule."
      return
    }
    snapshot = response.snapshot
    errorMessage = nil
  }

  func runNow(ruleId: String) async {
    guard runningRuleID == nil else { return }
    runningRuleID = ruleId
    defer { runningRuleID = nil }
    guard let response = await backend.runNow(ruleId) else {
      errorMessage = "Run Now requires the local host to be running."
      return
    }
    snapshot = response.snapshot
    errorMessage = nil
  }
}
