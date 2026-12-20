import Foundation
import Observation
import TamokClient
import TamokProtocol

/// Trigger choice in the iOS automation creator (`TAM-249`).
nonisolated enum AutomationTriggerChoice: String, CaseIterable, Equatable, Sendable {
  case interval
  case daily
  case prReviewComments
  case ciFailure

  var title: String {
    switch self {
    case .interval: "Interval"
    case .daily: "Daily time"
    case .prReviewComments: "PR comments (gh)"
    case .ciFailure: "CI failure (gh)"
    }
  }
}

/// View model for host-local automations on iOS (`TAM-249`). Every write runs only from an explicit tap.
@Observable
final class AutomationsViewModel {
  private let client: any AutomationsClientProtocol

  private(set) var snapshot = AutomationsSnapshot()
  private(set) var isLoading = false
  private(set) var isSaving = false
  private(set) var runningRuleID: String?
  private(set) var errorMessage: String?

  var draftName = ""
  var draftRepoPath = ""
  var draftAgent: StartAgent = .claude
  var draftTemplate: AutomationTemplate = .prReview
  var draftTrigger: AutomationTriggerChoice = .interval
  var draftIntervalMinutes = 60
  var draftDailyHour = 9
  var draftDailyMinute = 0
  var draftQuotaPausePercent = AutomationLimits.defaultWeeklyQuotaPausePercent
  var draftCustomPrompt = ""

  init(client: any AutomationsClientProtocol, defaultRepoPath: String = "") {
    self.client = client
    draftRepoPath = defaultRepoPath
    applyTemplate(.prReview)
  }

  var quotaBadgeText: String {
    let usage = snapshot.weeklyPercentUsed.map { "\(Int($0.rounded()))% weekly used" } ?? "Weekly usage unknown"
    return snapshot.quotaGuardPaused ? "Quota Guard Paused · \(usage)" : "Quota Guard Active · \(usage)"
  }

  func applyTemplate(_ template: AutomationTemplate) {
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

  func clearError() {
    errorMessage = nil
  }

  func load() async {
    guard !isLoading else { return }
    isLoading = true
    defer { isLoading = false }
    do {
      snapshot = try await client.list()
      errorMessage = nil
    } catch {
      errorMessage = error.message
    }
  }

  func buildDraftRule() throws(AutomationValidationError) -> AutomationRule {
    let repo = draftRepoPath.trimmingCharacters(in: .whitespacesAndNewlines)
    let trigger: AutomationTrigger = switch draftTrigger {
    case .interval: .intervalMinutes(draftIntervalMinutes)
    case .daily: .dailyAt(hour: draftDailyHour, minute: draftDailyMinute)
    case .prReviewComments: .prReviewComments(repoPath: repo)
    case .ciFailure: .ciFailure(repoPath: repo)
    }
    let prompt = draftCustomPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
    let raw = AutomationRule(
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
    return try AutomationSafety.validatedRule(raw)
  }

  func addDraftRule() async -> Bool {
    guard !isSaving else { return false }
    let rule: AutomationRule
    do {
      rule = try buildDraftRule()
    } catch {
      errorMessage = error.message
      return false
    }
    isSaving = true
    defer { isSaving = false }
    do {
      let response = try await client.save(rule)
      snapshot = response.snapshot
      draftCustomPrompt = ""
      errorMessage = nil
      return true
    } catch {
      errorMessage = error.message
      return false
    }
  }

  func toggle(rule: AutomationRule, enabled: Bool) async {
    guard !isSaving else { return }
    isSaving = true
    defer { isSaving = false }
    do {
      let response = try await client.toggle(id: rule.id, enabled: enabled)
      snapshot = response.snapshot
      errorMessage = nil
    } catch {
      errorMessage = error.message
    }
  }

  func runNow(ruleId: String) async {
    guard runningRuleID == nil else { return }
    runningRuleID = ruleId
    defer { runningRuleID = nil }
    do {
      let response = try await client.runNow(id: ruleId)
      snapshot = response.snapshot
      errorMessage = nil
    } catch {
      errorMessage = error.message
    }
  }

  func delete(ruleId: String) async {
    guard !isSaving else { return }
    isSaving = true
    defer { isSaving = false }
    do {
      let response = try await client.delete(id: ruleId)
      snapshot = response.snapshot
      errorMessage = nil
    } catch {
      errorMessage = error.message
    }
  }
}
