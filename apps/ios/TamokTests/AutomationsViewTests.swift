import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// Unit tests for the iOS `AutomationsViewModel` (`TAM-249`).
@Suite(.timeLimit(.minutes(5)))
struct AutomationsViewTests {
  @Test func templateSelectionQuotaBadgeAndCRUDFlow() async throws {
    let initial = AutomationsSnapshot(
      rules: [
        AutomationRule(
          id: "r-existing", name: "Existing Digest", repoPath: "/Users/example/dev/tamok",
          template: .dailyDigest, trigger: .dailyAt(hour: 8, minute: 0)
        ),
      ],
      quotaGuardPaused: false,
      weeklyPercentUsed: 52
    )
    let client = InMemoryAutomationsClient(snapshot: initial)
    let model = AutomationsViewModel(client: client, defaultRepoPath: "/Users/example/dev/tamok")

    await model.load()
    #expect(model.snapshot.rules.count == 1)
    #expect(model.quotaBadgeText.contains("Quota Guard Active"))
    #expect(model.quotaBadgeText.contains("52%"))

    model.applyTemplate(.bugReproduction)
    #expect(model.draftTrigger == .ciFailure)
    #expect(model.draftName == "Bug Reproduction")
    #expect(model.draftQuotaPausePercent == AutomationLimits.defaultWeeklyQuotaPausePercent)

    model.draftName = "Nightly CI Repro"
    model.draftQuotaPausePercent = 99 // Clamped cleanly to <= 95%
    let added = await model.addDraftRule()
    #expect(added)
    #expect(model.snapshot.rules.count == 2)
    let created = try #require(model.snapshot.rules.first(where: { $0.name == "Nightly CI Repro" }))
    #expect(created.weeklyQuotaPausePercent == AutomationLimits.maxWeeklyQuotaPausePercent)
    #expect(created.inboxGroup == AutomationLimits.defaultInboxGroup)

    await model.toggle(rule: created, enabled: false)
    #expect(model.snapshot.rules.first(where: { $0.id == created.id })?.enabled == false)

    await model.runNow(ruleId: created.id)
    #expect(model.snapshot.recentRuns.first?.outcome == .started)
    #expect(model.snapshot.recentRuns.first?.worktreeBranch?.hasPrefix("auto/") == true)

    await model.delete(ruleId: created.id)
    #expect(model.snapshot.rules.count == 1)
  }

  @Test func customTemplateRequiresPromptAndDisplaysQuotaPauseBadge() async {
    let pausedClient = InMemoryAutomationsClient(snapshot: AutomationsSnapshot(
      rules: [], quotaGuardPaused: true, weeklyPercentUsed: 86
    ))
    let model = AutomationsViewModel(client: pausedClient, defaultRepoPath: "/Users/example/dev/tamok")
    await model.load()
    #expect(model.quotaBadgeText.contains("Quota Guard Paused"))

    model.applyTemplate(.custom)
    model.draftCustomPrompt = "   "
    let saved = await model.addDraftRule()
    #expect(!saved)
    #expect(model.errorMessage?.contains("prompt") == true)

    model.clearError()
    #expect(model.errorMessage == nil)

    model.draftRepoPath = "   "
    let missingRepoSaved = await model.addDraftRule()
    #expect(!missingRepoSaved)
    #expect(model.errorMessage != nil)
  }
}
